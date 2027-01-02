import AppKit
import ChromeMetrics
import Foundation

/// One HTTP authentication challenge shown in the pane.
public struct BrowserHTTPAuthChallenge: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let realm: String?
    public let isProxy: Bool
    public let previousFailureCount: Int
    public let proposedUsername: String?

    public init(
        host: String,
        port: Int,
        realm: String? = nil,
        isProxy: Bool = false,
        previousFailureCount: Int = 0,
        proposedUsername: String? = nil
    ) {
        self.host = host
        self.port = port
        self.realm = realm
        self.isProxy = isProxy
        self.previousFailureCount = previousFailureCount
        self.proposedUsername = proposedUsername
    }

    public var isRetry: Bool {
        previousFailureCount > 0
    }

    public var title: String {
        isRetry ? "Sign in to \(host) again" : "Sign in to \(host)"
    }

    public var detail: String {
        var text = "This page asked for a username and password."
        if let realm, !realm.isEmpty {
            text += " The site says \"\(realm)\"."
        }
        if isRetry {
            text += " The last username or password was not accepted."
        }
        if isProxy {
            text += " The request goes through a proxy."
        }
        return text
    }
}

/// What the person chose in the authentication sheet.
public enum BrowserHTTPAuthDecision: Equatable, Sendable {
    case cancel
    case credential(username: String, password: String)

    public var urlCredential: URLCredential? {
        guard case .credential(let username, let password) = self, !username.isEmpty else {
            return nil
        }
        return URLCredential(user: username, password: password, persistence: .forSession)
    }
}

/// Turns a WebKit challenge into the pane's own value and back.
///
/// Only username/password methods get a sheet. Server trust and other
/// challenges keep WebKit's default handling; P12.2 owns certificate policy.
public enum BrowserHTTPAuthPolicy {
    private static let credentialMethods: Set<String> = [
        NSURLAuthenticationMethodDefault,
        NSURLAuthenticationMethodHTTPBasic,
        NSURLAuthenticationMethodHTTPDigest,
        NSURLAuthenticationMethodNTLM,
    ]

    public static func isCredentialChallenge(_ space: URLProtectionSpace) -> Bool {
        credentialMethods.contains(space.authenticationMethod)
    }

    public static func challenge(
        from space: URLProtectionSpace,
        previousFailureCount: Int,
        proposedCredential: URLCredential?
    ) -> BrowserHTTPAuthChallenge? {
        guard isCredentialChallenge(space) else { return nil }
        return BrowserHTTPAuthChallenge(
            host: space.host,
            port: space.port,
            realm: space.realm,
            isProxy: space.isProxy(),
            previousFailureCount: previousFailureCount,
            proposedUsername: proposedCredential?.user
        )
    }

    public static func disposition(
        _ decision: BrowserHTTPAuthDecision
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        switch decision {
        case .cancel:
            return (.cancelAuthenticationChallenge, nil)
        case .credential(let username, let password):
            let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.useCredential, URLCredential(user: trimmed, password: password, persistence: .forSession))
        }
    }
}

/// The AppKit sheet that asks for a username and password.
@MainActor
public final class BrowserHTTPAuthSheet {
    public let prompt: BrowserHTTPAuthChallenge
    public let alert: NSAlert
    public let usernameField: NSTextField
    public let passwordField: NSSecureTextField

    public init(prompt: BrowserHTTPAuthChallenge) {
        self.prompt = prompt
        alert = NSAlert()
        usernameField = NSTextField()
        passwordField = NSSecureTextField()

        alert.alertStyle = .informational
        alert.messageText = prompt.title
        alert.informativeText = prompt.detail
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")

        usernameField.stringValue = prompt.proposedUsername ?? ""
        usernameField.placeholderString = "Username"
        usernameField.setAccessibilityLabel("Username")
        usernameField.translatesAutoresizingMaskIntoConstraints = false
        usernameField.widthAnchor.constraint(greaterThanOrEqualToConstant: ChromeMetrics.Browser.authFieldMinWidth).isActive = true

        passwordField.placeholderString = "Password"
        passwordField.setAccessibilityLabel("Password")
        passwordField.translatesAutoresizingMaskIntoConstraints = false
        passwordField.widthAnchor.constraint(greaterThanOrEqualToConstant: ChromeMetrics.Browser.authFieldMinWidth).isActive = true

        let accessory = NSStackView(views: [usernameField, passwordField])
        accessory.orientation = .vertical
        accessory.spacing = ChromeMetrics.Space.m
        accessory.edgeInsets = ChromeMetrics.Browser.authAccessoryInsets
        accessory.frame = NSRect(origin: .zero, size: ChromeMetrics.Browser.authAccessorySize)
        alert.accessoryView = accessory
    }

    public var username: String {
        usernameField.stringValue
    }

    public var password: String {
        passwordField.stringValue
    }

    public func decision(for response: NSApplication.ModalResponse) -> BrowserHTTPAuthDecision {
        guard response == .alertFirstButtonReturn else { return .cancel }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .cancel }
        return .credential(username: name, password: password)
    }

    public func runModal() -> BrowserHTTPAuthDecision {
        decision(for: alert.runModal())
    }

    public static func present(
        in window: NSWindow?,
        prompt: BrowserHTTPAuthChallenge,
        completion: @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void
    ) {
        guard let window else {
            completion(.cancel)
            return
        }
        let sheet = BrowserHTTPAuthSheet(prompt: prompt)
        sheet.alert.beginSheetModal(for: window) { response in
            completion(sheet.decision(for: response))
        }
    }
}
