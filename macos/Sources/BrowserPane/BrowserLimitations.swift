import Foundation

/// What an embedded page cannot do, stated in the pane before it is hit.
///
/// WebKit in a `WKWebView` is not a full browser: it has no passkey UI of its
/// own and some services reject it. The pane says so up front and offers the
/// default browser instead of letting a sign-in fail with no explanation.
public enum BrowserLimitations {
    public static let title = "Browser limits"

    public static let downloads =
        "Downloads save to your Downloads folder; this pane shows the exact destination."

    public static let popups =
        "A pop-up opens in a new tab only after you click. Pages cannot open windows on their own."

    public static let signIn =
        "Some sign-ins, including passkeys, do not work in embedded pages."

    public static let detail = "\(downloads) \(popups) \(signIn)"

    public static let openExternalTitle = "Open in Default Browser"
    public static let dismissTitle = "Dismiss"
    public static let passkeyHelp = "Open in your default browser to use a passkey."
}
