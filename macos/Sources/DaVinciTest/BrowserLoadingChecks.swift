import DaVinciKit
import Foundation

@MainActor
enum BrowserLoadingChecks {
    static func run(_ check: (String, Bool) -> Void) {
        navigationChecks(check)
        transportSecurityChecks(check)
        bundleChecks(check)
        certificateTrustChecks(check)
        indicatorChecks(check)
    }

    private static func navigationChecks(_ check: (String, Bool) -> Void) {
        expectNavigation(
            "https://example.com/",
            security: .secure,
            webContent: true,
            check
        )
        expectNavigation(
            "http://example.com/",
            security: .notSecure,
            webContent: true,
            check
        )
        expectNavigation(
            "http://localhost:3000/app",
            security: .notSecure,
            webContent: true,
            check
        )
        expectNavigation(
            "http://127.0.0.1:8080/",
            security: .notSecure,
            webContent: true,
            check
        )
        expectNavigation(
            "http://[::1]:9000/",
            security: .notSecure,
            webContent: true,
            check
        )

        check(
            "loading: HTTPS has no Not secure label",
            BrowserSecurity.secure.label == nil
        )
        check(
            "loading: HTTP is labeled Not secure",
            BrowserSecurity.notSecure.label == "Not secure"
        )
        check(
            "loading: HTTP is insecure",
            BrowserSecurity.notSecure.isInsecure && !BrowserSecurity.secure.isInsecure
        )

        if case .success(let about) = BrowserLoadingPolicy.evaluate(URL(string: "about:blank")!) {
            check("loading: about:blank is internal", about.security == .none)
            check("loading: about:blank is not web content", !about.isWebContent)
        } else {
            check("loading: about:blank is allowed", false)
        }

        expectRejection("file:///etc/passwd", equals: .blockedScheme("file"), check)
        expectRejection(
            "javascript:alert(1)",
            equals: .blockedScheme("javascript"),
            check
        )
        expectRejection(
            "data:text/html,hello",
            equals: .blockedScheme("data"),
            check
        )
        expectRejection(
            "mailto:dev@example.com",
            equals: .unsupportedScheme("mailto"),
            check
        )
        expectRejection(
            "about:config",
            equals: .unsupportedScheme("about"),
            check
        )

        check(
            "loading: nil URL has no security badge",
            BrowserLoadingPolicy.security(for: nil) == .none
        )
        check(
            "loading: file URL has no security badge",
            BrowserLoadingPolicy.security(for: URL(string: "file:///tmp/x")!) == .none
        )
    }

    private static func transportSecurityChecks(_ check: (String, Bool) -> Void) {
        let defaults = BrowserAppTransportSecurity.webContentOnly
        check(
            "ats: native arbitrary loads stay off",
            !defaults.allowsArbitraryLoads
        )
        check(
            "ats: web content HTTP is on",
            defaults.allowsArbitraryLoadsInWebContent
        )
        check(
            "ats: policy is web-content-only",
            defaults.permitsHTTPInWebContentOnly
        )

        let plist = defaults.infoPlistValue
        let parsed = BrowserAppTransportSecurity(infoPlist: plist)
        check("ats: plist round trips", parsed == defaults)
        check(
            "ats: plist names the exception dictionary",
            (plist[BrowserAppTransportSecurity.dictionaryKey] as? [String: Any]) != nil
        )

        let arbitrary = BrowserAppTransportSecurity(
            allowsArbitraryLoads: true,
            allowsArbitraryLoadsInWebContent: true
        )
        check(
            "ats: blanket arbitrary loads are rejected",
            !arbitrary.permitsHTTPInWebContentOnly
        )

        let nativeOnly = BrowserAppTransportSecurity(
            allowsArbitraryLoads: false,
            allowsArbitraryLoadsInWebContent: false
        )
        check(
            "ats: no exception when web content key is off",
            !nativeOnly.permitsHTTPInWebContentOnly
        )

        check(
            "ats: missing dictionary fails closed",
            BrowserAppTransportSecurity(infoPlist: [:]) == nil
        )
        let missingKeys = BrowserAppTransportSecurity(infoPlist: [
            BrowserAppTransportSecurity.dictionaryKey: [String: Any](),
        ])
        check(
            "ats: missing keys fail closed",
            missingKeys == BrowserAppTransportSecurity(
                allowsArbitraryLoads: false,
                allowsArbitraryLoadsInWebContent: false
            )
        )
    }

    private static func bundleChecks(_ check: (String, Bool) -> Void) {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repository.appendingPathComponent("scripts/bundle")
        guard let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            check("bundle: scripts/bundle is readable", false)
            return
        }

        let compact = script.components(separatedBy: .whitespacesAndNewlines).joined()
        check("bundle: scripts/bundle is readable", true)
        check(
            "bundle: writes App Transport Security",
            compact.contains("<key>NSAppTransportSecurity</key>")
        )
        check(
            "bundle: native arbitrary loads stay off",
            compact.contains("<key>NSAllowsArbitraryLoads</key><false/>")
        )
        check(
            "bundle: web content HTTP is on",
            compact.contains("<key>NSAllowsArbitraryLoadsInWebContent</key><true/>")
        )
        check(
            "bundle: blanket arbitrary loads are absent",
            !compact.contains("<key>NSAllowsArbitraryLoads</key><true/>")
        )
    }

    private static func certificateTrustChecks(_ check: (String, Bool) -> Void) {
        check("cert: localhost is loopback", BrowserCertificateTrust.isLoopback(host: "localhost"))
        check(
            "cert: LOCALHOST is loopback",
            BrowserCertificateTrust.isLoopback(host: "LOCALHOST")
        )
        check(
            "cert: a localhost subdomain is loopback",
            BrowserCertificateTrust.isLoopback(host: "dev.localhost")
        )
        check("cert: 127.0.0.1 is loopback", BrowserCertificateTrust.isLoopback(host: "127.0.0.1"))
        check("cert: 127.255.255.254 is loopback", BrowserCertificateTrust.isLoopback(host: "127.255.255.254"))
        check("cert: ::1 is loopback", BrowserCertificateTrust.isLoopback(host: "::1"))
        check("cert: [::1] is loopback", BrowserCertificateTrust.isLoopback(host: "[::1]"))
        check("cert: example.com is not loopback", !BrowserCertificateTrust.isLoopback(host: "example.com"))
        check("cert: 10.0.0.1 is not loopback", !BrowserCertificateTrust.isLoopback(host: "10.0.0.1"))
        check("cert: 127.0.0 is not loopback", !BrowserCertificateTrust.isLoopback(host: "127.0.0"))
        check("cert: 127.0.0.999 is not loopback", !BrowserCertificateTrust.isLoopback(host: "127.0.0.999"))

        var trust = BrowserCertificateTrust()
        check(
            "cert: valid system trust uses the default",
            trust.decision(host: "example.com", systemTrusted: true) == .useSystemValidation
        )
        check(
            "cert: invalid remote certificate is rejected",
            trust.decision(host: "example.com", systemTrusted: false) == .reject
        )
        check(
            "cert: invalid loopback certificate asks first",
            trust.decision(host: "localhost", systemTrusted: false) == .askUser(host: "localhost")
        )
        check(
            "cert: non-loopback cannot be trusted",
            !trust.trust(host: "example.com")
        )
        check("cert: refused trust records nothing", trust.trustedHostCount == 0)
        check(
            "cert: explicit loopback trust is recorded",
            trust.trust(host: "localhost")
        )
        check(
            "cert: trusted loopback is allowed",
            trust.decision(host: "localhost", systemTrusted: false) == .allowLoopback(host: "localhost")
        )
        check(
            "cert: trust is per host",
            trust.decision(host: "127.0.0.1", systemTrusted: false) == .askUser(host: "127.0.0.1")
        )
        check("cert: one host is trusted", trust.trustedHostCount == 1)

        _ = trust.trust(host: "127.0.0.1")
        check("cert: two loopback hosts can be trusted", trust.trustedHostCount == 2)
        trust.revoke(host: "localhost")
        check("cert: revoke forgets one host", !trust.isTrusted(host: "localhost"))
        check("cert: revoke keeps another host", trust.isTrusted(host: "127.0.0.1"))
        trust.reset()
        check("cert: reset forgets every host", trust.trustedHostCount == 0)
        check(
            "cert: reset asks again",
            trust.decision(host: "127.0.0.1", systemTrusted: false) == .askUser(host: "127.0.0.1")
        )

        var firstSession = BrowserCertificateTrust()
        _ = firstSession.trust(host: "localhost")
        let secondSession = BrowserCertificateTrust()
        check(
            "cert: trust is session only",
            !secondSession.isTrusted(host: "localhost")
        )
        check(
            "cert: a new session asks again",
            secondSession.decision(host: "localhost", systemTrusted: false) == .askUser(host: "localhost")
        )
        check(
            "cert: a host is normalized",
            firstSession.isTrusted(host: "LOCALHOST.") && firstSession.isTrusted(host: "LocalHost")
        )
    }

    private static func indicatorChecks(_ check: (String, Bool) -> Void) {
        let indicator = BrowserSecurityIndicator()
        check("indicator: starts hidden", indicator.isHidden)
        check("indicator: starts with no badge", indicator.security == .none)
        check("indicator: starts silent to VoiceOver", !indicator.isAccessibilityElement())

        indicator.apply(.notSecure)
        check("indicator: HTTP shows a badge", !indicator.isHidden)
        check("indicator: HTTP says Not secure", indicator.label.stringValue == "Not secure")
        check("indicator: HTTP is a VoiceOver element", indicator.isAccessibilityElement())
        check(
            "indicator: HTTP has a VoiceOver label",
            indicator.accessibilityLabel() == "Not secure"
        )
        check(
            "indicator: HTTP explains the risk",
            indicator.accessibilityHelp() == BrowserSecurityIndicator.warningHelp
        )

        indicator.apply(.secure)
        check("indicator: HTTPS hides the badge", indicator.isHidden)
        check("indicator: HTTPS clears the text", indicator.label.stringValue.isEmpty)
        check("indicator: HTTPS is silent to VoiceOver", !indicator.isAccessibilityElement())

        indicator.apply(.notSecure)
        indicator.apply(.none)
        check("indicator: an empty pane hides the badge", indicator.isHidden)
        check(
            "indicator: an empty pane leaves a tooltip",
            indicator.label.toolTip == nil
        )
    }

    private static func expectNavigation(
        _ text: String,
        security: BrowserSecurity,
        webContent: Bool,
        _ check: (String, Bool) -> Void
    ) {
        guard let url = URL(string: text) else {
            check("loading: parse \(text)", false)
            return
        }
        switch BrowserLoadingPolicy.evaluate(url) {
        case .success(let navigation):
            check("loading: \(text) is allowed", true)
            check("loading: \(text) security", navigation.security == security)
            check("loading: \(text) web content", navigation.isWebContent == webContent)
        case .failure:
            check("loading: \(text) is allowed", false)
        }
    }

    private static func expectRejection(
        _ text: String,
        equals expected: BrowserLoadingPolicy.Rejection,
        _ check: (String, Bool) -> Void
    ) {
        guard let url = URL(string: text) else {
            check("loading: parse \(text)", false)
            return
        }
        switch BrowserLoadingPolicy.evaluate(url) {
        case .success:
            check("loading: \(text) is blocked", false)
        case .failure(let rejection):
            check("loading: \(text) rejection", rejection == expected)
        }
    }
}
