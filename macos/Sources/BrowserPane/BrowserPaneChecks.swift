import AppKit
import Foundation

/// App-runner checks for the browser pane. Most checks use a fake page. The lazy
/// and profile restore checks use real WebKit without network access.
@MainActor
public enum BrowserPaneChecks {
    public static func run(_ check: (String, Bool) -> Void) {
        addressChecks(check)
        zoomChecks(check)
        lazyWebViewChecks(check)
        navigationChecks(check)
        findChecks(check)
        zoomControlChecks(check)
        inspectorChecks(check)
        externalBrowserChecks(check)
        crashChecks(check)
        restoreChecks(check)
        crossProfileRestoreChecks(check)
        reloadPolicyChecks(check)
        navigationFailureChecks(check)
        reloadRetryChecks(check)
        profileRetryChecks(check)
        reloadRetryVisibilityChecks(check)
        downloadDestinationChecks(check)
        downloadModelChecks(check)
        popupChecks(check)
        authenticationChecks(check)
        limitsChecks(check)
        BrowserMemoryChecks.run(check)
    }

    private static func addressChecks(_ check: (String, Bool) -> Void) {
        check(
            "browser address: bare host defaults to https",
            BrowserAddress.url(from: "example.com")?.absoluteString == "https://example.com"
        )
        check(
            "browser address: localhost defaults to http",
            BrowserAddress.url(from: "localhost:3000")?.absoluteString == "http://localhost:3000"
        )
        check(
            "browser address: loopback IPv4 defaults to http",
            BrowserAddress.url(from: "127.0.0.1:8080/x")?.absoluteString == "http://127.0.0.1:8080/x"
        )
        check(
            "browser address: IPv6 loopback defaults to http",
            BrowserAddress.url(from: "[::1]:3000")?.absoluteString == "http://[::1]:3000"
        )
        check(
            "browser address: explicit https is kept",
            BrowserAddress.url(from: "https://example.com/a?b=c")?.absoluteString == "https://example.com/a?b=c"
        )
        check(
            "browser address: localhost lookalike keeps https",
            BrowserAddress.url(from: "localhost.example.com")?.absoluteString == "https://localhost.example.com"
        )
        check(
            "browser address: loopback lookalike keeps https",
            BrowserAddress.url(from: "127.0.0.1.example.com")?.absoluteString == "https://127.0.0.1.example.com"
        )
        check(
            "browser address: about is allowed",
            BrowserAddress.url(from: "about:blank")?.absoluteString == "about:blank"
        )
        check("browser address: empty is rejected", BrowserAddress.url(from: "   ") == nil)
        check("browser address: file is rejected", BrowserAddress.url(from: "file:///etc/passwd") == nil)
        check(
            "browser address: javascript is rejected",
            BrowserAddress.url(from: "javascript:alert(1)") == nil
        )
        check("browser address: malformed host is rejected", BrowserAddress.url(from: "http://") == nil)
    }

    private static func zoomChecks(_ check: (String, Bool) -> Void) {
        check("browser zoom: default is 100 percent", BrowserZoom.percent(1.0) == 100)
        check("browser zoom: clamps low", BrowserZoom.clamped(0.1) == BrowserZoom.minimum)
        check("browser zoom: clamps high", BrowserZoom.clamped(9) == BrowserZoom.maximum)
        check("browser zoom: non-finite falls back to 100", BrowserZoom.clamped(.nan) == 1.0)
        check("browser zoom: increase uses the step", BrowserZoom.increased(1.0) == BrowserZoom.step)
        check("browser zoom: decrease uses the step", BrowserZoom.decreased(BrowserZoom.step) == 1.0)
        check(
            "browser zoom: percent rounds",
            BrowserZoom.percent(BrowserZoom.increased(1.0)) == 125
        )
    }

    private static func lazyWebViewChecks(_ check: (String, Bool) -> Void) {
        let page = WebKitBrowserPage()
        check("browser lazy: no web view at construction", !page.hasCreatedWebView)
        _ = page.view
        check("browser lazy: hosting the container builds nothing", !page.hasCreatedWebView)
        check("browser lazy: reading zoom builds nothing", page.pageZoom == 1.0 && !page.hasCreatedWebView)
    }

    private static func navigationChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser navigation: starts without an address", !pane.view.state.hasAddress)
        check("browser navigation: rejects a file URL", !pane.navigate(to: "file:///etc/passwd"))
        check("browser navigation: rejected URL does not load", page.loads.isEmpty)
        check("browser navigation: records the rejected text", pane.lastRejectedAddress == "file:///etc/passwd")

        check("browser navigation: accepts a bare host", pane.navigate(to: "example.com/docs"))
        check("browser navigation: loaded once", page.loads.count == 1)
        check(
            "browser navigation: normalized URL",
            page.loads.first?.absoluteString == "https://example.com/docs"
        )
        check("browser navigation: address field follows", pane.view.addressField.stringValue == "https://example.com/docs")
        check("browser navigation: pane has an address", pane.view.state.hasAddress)

        page.canGoBack = true
        page.canGoForward = true
        page.notifyStateChange()
        check("browser navigation: back button enables", pane.view.backButton.isEnabled)
        check("browser navigation: forward button enables", pane.view.forwardButton.isEnabled)

        pane.goBack()
        pane.goForward()
        check("browser navigation: back reaches the page", page.backCount == 1)
        check("browser navigation: forward reaches the page", page.forwardCount == 1)

        check("browser navigation: workspace load accepts https", pane.load(URL(string: "https://localhost:4000")!))
        check("browser navigation: workspace load rejects file", !pane.load(URL(fileURLWithPath: "/tmp/x.html")))
    }

    private static func findChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser find: starts hidden", pane.view.findBar.isHidden)
        pane.showFind()
        check("browser find: show makes it visible", !pane.view.findBar.isHidden)
        check("browser find: state tracks visibility", pane.isFindVisible)

        page.findResult = true
        pane.find("needle", forward: true)
        check("browser find: query reaches the page", page.findCalls.last?.query == "needle")
        check("browser find: forward direction reaches the page", page.findCalls.last?.forward == true)
        check("browser find: found status", pane.view.findStatusLabel.stringValue == "Found")

        page.findResult = false
        pane.find("missing", forward: false)
        check("browser find: backward direction reaches the page", page.findCalls.last?.forward == false)
        check("browser find: missing status", pane.view.findStatusLabel.stringValue == "Not found")

        let count = page.findCalls.count
        pane.find("   ", forward: true)
        check("browser find: blank query does nothing", page.findCalls.count == count)

        pane.closeFind()
        check("browser find: close hides the bar", pane.view.findBar.isHidden)
        check("browser find: close clears the status", pane.view.findStatusLabel.stringValue.isEmpty)
    }

    private static func zoomControlChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        pane.zoomIn()
        check("browser zoom control: zoom in reaches the page", page.pageZoom == BrowserZoom.step)
        check("browser zoom control: state follows", pane.zoom == BrowserZoom.step)
        check("browser zoom control: percent in UI", pane.view.state.zoomPercent == 125)

        pane.zoomOut()
        check("browser zoom control: zoom out returns to 100", page.pageZoom == 1.0)

        pane.setZoom(50)
        check("browser zoom control: high zoom is clamped", pane.zoom == BrowserZoom.maximum)
        check("browser zoom control: page receives the clamp", page.pageZoom == BrowserZoom.maximum)

        pane.resetZoom()
        check("browser zoom control: reset returns to 100", pane.zoom == 1.0)
    }

    private static func inspectorChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })

        check("browser inspector: inspectable by default", pane.isInspectable)
        pane.toggleInspector()
        check("browser inspector: toggle disables", !pane.isInspectable)
        check("browser inspector: page receives the change", !page.isInspectable)
        pane.setInspectable(true)
        check("browser inspector: explicit enable", page.isInspectable)
    }

    private static func externalBrowserChecks(_ check: (String, Bool) -> Void) {
        var opened: [URL] = []
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { url in
            opened.append(url)
            return true
        })

        check("browser external: no page does nothing", !pane.openInDefaultBrowser())
        check("browser external: no page opens nothing", opened.isEmpty)

        _ = pane.navigate(to: "localhost:3000")
        check("browser external: opens the current page", pane.openInDefaultBrowser())
        check("browser external: passes the URL", opened.last?.absoluteString == "http://localhost:3000")
    }

    private static func crashChecks(_ check: (String, Bool) -> Void) {
        let firstPage = FakeBrowserPage()
        let secondPage = FakeBrowserPage()
        let first = BrowserPaneController(page: firstPage, openExternal: { _ in true })
        let second = BrowserPaneController(page: secondPage, openExternal: { _ in true })

        _ = first.navigate(to: "localhost:3000")
        _ = second.navigate(to: "localhost:3001")

        firstPage.simulateProcessTermination()

        check("browser crash: only the crashed pane shows failure", first.failure == .crashed && second.failure == .none)
        check("browser crash: crashed overlay is visible", !first.view.failureOverlay.isHidden)
        check("browser crash: other pane overlay stays hidden", second.view.failureOverlay.isHidden)
        check("browser crash: crashed pane offers Reload", first.view.failureOverlay.reloadButton.title == "Reload")
        check("browser crash: Reload binds Return", first.view.failureOverlay.reloadButton.keyEquivalent == "\r")
        check("browser crash: other pane has no action", second.view.failureOverlay.reloadButton.isHidden)
        check("browser crash: title names the stopped process", first.view.failureOverlay.titleLabel.stringValue == "Page process stopped")
        check("browser crash: keeps the URL", first.currentURL?.absoluteString == "http://localhost:3000")
        check(
            "browser crash: exposes an accessibility label",
            first.view.failureOverlay.accessibilityLabel() == "Page process stopped"
        )

        let reloadsBefore = firstPage.reloadCount
        first.view.failureOverlay.reloadButton.performClick(nil)
        check("browser crash: Reload reloads the page", firstPage.reloadCount == reloadsBefore + 1)
        check("browser crash: Reload clears this pane's overlay", first.view.failureOverlay.isHidden)
        check("browser crash: Reload leaves other pane alone", second.view.failureOverlay.isHidden)
        check("browser crash: reload keeps the URL", first.currentURL?.absoluteString == "http://localhost:3000")
    }

    private static func downloadDestinationChecks(_ check: (String, Bool) -> Void) {
        check(
            "browser downloads: strips a parent directory",
            BrowserDownloadDestination.sanitizedFilename("../evil.txt") == "evil.txt"
        )
        check(
            "browser downloads: strips an absolute path",
            BrowserDownloadDestination.sanitizedFilename("/etc/passwd") == "passwd"
        )
        check(
            "browser downloads: a dot name falls back",
            BrowserDownloadDestination.sanitizedFilename("..") == BrowserDownloadDestination.fallbackFilename
        )
        check(
            "browser downloads: an empty name falls back",
            BrowserDownloadDestination.sanitizedFilename("   ") == BrowserDownloadDestination.fallbackFilename
        )
        check(
            "browser downloads: a hidden name loses its dot",
            BrowserDownloadDestination.sanitizedFilename(".hidden") == "hidden"
        )
        check(
            "browser downloads: a control character is removed",
            !BrowserDownloadDestination.sanitizedFilename("a\u{0}b").contains("\u{0}")
        )

        let directory = URL(fileURLWithPath: "/tmp/daVinci-download-checks", isDirectory: true)
        let free = BrowserDownloadDestination(directory: directory, fileExists: { _ in false })
        check(
            "browser downloads: the destination stays in the folder",
            free.fileURL(forSuggestedFilename: "report.pdf").deletingLastPathComponent() == directory
        )
        check(
            "browser downloads: keeps the offered name when free",
            free.fileURL(forSuggestedFilename: "report.pdf").lastPathComponent == "report.pdf"
        )
        check(
            "browser downloads: keeps a name without an extension",
            free.fileURL(forSuggestedFilename: "notes").lastPathComponent == "notes"
        )

        let taken: Set<String> = ["report.pdf", "report 2.pdf"]
        let busy = BrowserDownloadDestination(
            directory: directory,
            fileExists: { taken.contains($0.lastPathComponent) }
        )
        check(
            "browser downloads: numbers a taken name",
            busy.fileURL(forSuggestedFilename: "report.pdf").lastPathComponent == "report 3.pdf"
        )
        check(
            "browser downloads: numbers a taken name without an extension",
            BrowserDownloadDestination(
                directory: directory,
                fileExists: { $0.lastPathComponent == "notes" }
            ).fileURL(forSuggestedFilename: "notes").lastPathComponent == "notes 2"
        )

        let exhausted = BrowserDownloadDestination(
            directory: directory,
            fileExists: { $0.lastPathComponent == "report.pdf" }
        )
        let fallback = exhausted.fileURL(forSuggestedFilename: "report.pdf", maximumAttempts: 1)
        check(
            "browser downloads: an exhausted name gets a unique fallback",
            fallback != directory.appendingPathComponent("report.pdf")
                && fallback.deletingLastPathComponent() == directory
                && fallback.lastPathComponent.hasPrefix("report-")
        )

        check(
            "browser downloads: a long name is bounded",
            BrowserDownloadDestination.sanitizedFilename(String(repeating: "a", count: 500)).count == 200
        )

        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            check("browser downloads: temp directory is created", false)
            return
        }

        let blockedByFile = root.appendingPathComponent("blocker", isDirectory: false)
        check(
            "browser downloads: creates a placeholder file",
            fileManager.createFile(atPath: blockedByFile.path, contents: Data())
        )
        check(
            "browser downloads: a file in the way fails cleanly",
            !BrowserDownloadDestination(directory: blockedByFile).ensureDirectory()
        )

        let writable = BrowserDownloadDestination(
            directory: root.appendingPathComponent("saved", isDirectory: true)
        )
        check("browser downloads: creates a missing folder", writable.ensureDirectory())
        check(
            "browser downloads: the folder exists afterwards",
            fileManager.fileExists(atPath: writable.directory.path)
        )
        check("browser downloads: an existing folder is accepted", writable.ensureDirectory())
    }

    private static func downloadModelChecks(_ check: (String, Bool) -> Void) {
        let directory = URL(fileURLWithPath: "/tmp/daVinci-download-model", isDirectory: true)
        let model = BrowserDownloadsModel(
            destination: BrowserDownloadDestination(directory: directory, fileExists: { _ in false })
        )
        var changes = 0
        model.onChange = { changes += 1 }

        check("browser downloads: a pane starts with no downloads", !model.isVisible)
        check("browser downloads: a pane starts with no summary", model.summary == nil)

        let first = model.begin(
            filename: "report.pdf",
            destination: directory.appendingPathComponent("report.pdf")
        )
        check("browser downloads: beginning makes the bar visible", model.isVisible)
        check("browser downloads: the newest download is first", model.latest?.id == first)
        check("browser downloads: progress is named", model.summary == "Downloading report.pdf")
        check("browser downloads: beginning notifies once", changes == 1)

        model.finish(first)
        check("browser downloads: finished state", model.latest?.state == .finished)
        check("browser downloads: finished summary", model.summary == "report.pdf saved")
        check("browser downloads: finishing notifies", changes == 2)

        let second = model.begin(
            filename: "large.zip",
            destination: directory.appendingPathComponent("large.zip")
        )
        model.fail(second, message: "No space left")
        check("browser downloads: failed state", model.latest?.state == .failed)
        check(
            "browser downloads: failure explains itself",
            model.summary == "large.zip failed: No space left"
        )

        model.cancel(second)
        check("browser downloads: cancelled state", model.latest?.state == .cancelled)
        check("browser downloads: cancelled summary", model.summary == "large.zip cancelled")

        let notifications = changes
        model.finish(UUID())
        check("browser downloads: an unknown id changes nothing", changes == notifications)
        check("browser downloads: records stay ordered", model.records.map(\.filename) == ["report.pdf", "large.zip"])
    }

    private static func popupChecks(_ check: (String, Bool) -> Void) {
        guard let child = URL(string: "https://example.com/child") else {
            check("browser popup: test URL parses", false)
            return
        }

        check(
            "browser popup: a script popup is not a request",
            BrowserPopupPolicy.request(url: child, userInitiated: false) == nil
        )
        check(
            "browser popup: a clicked popup is a request",
            BrowserPopupPolicy.request(url: child, userInitiated: true)?.url == child
        )
        check(
            "browser popup: a non-web popup is not a tab",
            BrowserPopupPolicy.request(url: URL(string: "mailto:dev@example.com"), userInitiated: true) == nil
        )
        check(
            "browser popup: a hostless popup is not a tab",
            BrowserPopupPolicy.request(url: URL(string: "https:///path"), userInitiated: true) == nil
        )

        let page = FakeBrowserPage()
        var tabbed: [URL] = []
        var fellBack: [URL] = []
        let pane = BrowserPaneController(page: page, openExternal: { url in
            fellBack.append(url)
            return true
        })
        pane.onOpenInNewTab = { url in
            tabbed.append(url)
            return true
        }

        page.simulatePopup(child, userInitiated: false)
        check("browser popup: a script popup opens nothing", tabbed.isEmpty && fellBack.isEmpty)

        page.simulatePopup(child, userInitiated: true)
        check("browser popup: a click becomes a tab", tabbed == [child])
        check("browser popup: the tab needs no fallback", fellBack.isEmpty)

        pane.onOpenInNewTab = { _ in false }
        page.simulatePopup(child, userInitiated: true)
        check("browser popup: a refused tab falls back to the browser", fellBack == [child])
    }

    private static func authenticationChecks(_ check: (String, Bool) -> Void) {
        let space = URLProtectionSpace(
            host: "dev.example.com",
            port: 80,
            protocol: "http",
            realm: "Development",
            authenticationMethod: NSURLAuthenticationMethodHTTPBasic
        )
        let proposed = URLCredential(user: "dev", password: "", persistence: .forSession)
        let challenge = BrowserHTTPAuthPolicy.challenge(
            from: space,
            previousFailureCount: 1,
            proposedCredential: proposed
        )
        check("browser auth: a basic challenge is offered", challenge != nil)
        check("browser auth: the host is kept", challenge?.host == "dev.example.com")
        check("browser auth: the realm is kept", challenge?.realm == "Development")
        check("browser auth: a retry is marked", challenge?.isRetry == true)
        check("browser auth: the proposed username is prefilled", challenge?.proposedUsername == "dev")
        check("browser auth: the sheet title names the retry", challenge?.title == "Sign in to dev.example.com again")

        let trust = URLProtectionSpace(
            host: "dev.example.com",
            port: 443,
            protocol: "https",
            realm: nil,
            authenticationMethod: NSURLAuthenticationMethodServerTrust
        )
        check("browser auth: a certificate is not a credential prompt", !BrowserHTTPAuthPolicy.isCredentialChallenge(trust))
        check(
            "browser auth: a certificate keeps default handling",
            BrowserHTTPAuthPolicy.challenge(from: trust, previousFailureCount: 0, proposedCredential: nil) == nil
        )

        let cancel = BrowserHTTPAuthPolicy.disposition(.cancel)
        check("browser auth: cancel rejects the challenge", cancel.0 == .cancelAuthenticationChallenge)
        check("browser auth: cancel sends no credential", cancel.1 == nil)

        let accepted = BrowserHTTPAuthPolicy.disposition(.credential(username: "  dev  ", password: "pw"))
        check("browser auth: a credential is used", accepted.0 == .useCredential)
        check("browser auth: the username is trimmed", accepted.1?.user == "dev")
        check("browser auth: the password is kept", accepted.1?.password == "pw")
        check("browser auth: a session credential is not persisted", accepted.1?.persistence == .forSession)

        let blank = BrowserHTTPAuthPolicy.disposition(.credential(username: "   ", password: "pw"))
        check("browser auth: a blank username cancels", blank.0 == .cancelAuthenticationChallenge)
        check("browser auth: a blank username sends nothing", blank.1 == nil)

        guard let prompt = challenge else {
            check("browser auth: the sheet gets a challenge", false)
            return
        }
        let sheet = BrowserHTTPAuthSheet(prompt: prompt)
        sheet.usernameField.stringValue = "dev"
        sheet.passwordField.stringValue = "pw"
        check(
            "browser auth: Sign In returns the credential",
            sheet.decision(for: .alertFirstButtonReturn) == .credential(username: "dev", password: "pw")
        )
        check(
            "browser auth: Cancel returns cancel",
            sheet.decision(for: .alertSecondButtonReturn) == .cancel
        )
        sheet.usernameField.stringValue = "   "
        check(
            "browser auth: Sign In without a username cancels",
            sheet.decision(for: .alertFirstButtonReturn) == .cancel
        )

        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })
        var presented: [BrowserHTTPAuthChallenge] = []
        var pending: (@MainActor @Sendable (BrowserHTTPAuthDecision) -> Void)?
        pane.authenticationPresenter = { offered, completion in
            presented.append(offered)
            pending = completion
        }
        var decided: BrowserHTTPAuthDecision?
        page.simulateAuthentication(prompt) { decided = $0 }
        check("browser auth: the pane presents the challenge", presented == [prompt])
        check("browser auth: the challenge stays pending", pane.lastAuthenticationChallenge == prompt)

        pending?(.credential(username: "dev", password: "pw"))
        check("browser auth: the answer reaches WebKit", decided == .credential(username: "dev", password: "pw"))
        check("browser auth: answering clears the pending challenge", pane.lastAuthenticationChallenge == nil)

        let detached = BrowserPaneController(page: FakeBrowserPage(), openExternal: { _ in true })
        var cancelled: BrowserHTTPAuthDecision?
        FakeBrowserPage().simulateAuthentication(prompt) { cancelled = $0 }
        check("browser auth: a detached pane without a presenter waits", cancelled == nil)
        detached.page.onAuthenticationRequest?(prompt) { cancelled = $0 }
        check("browser auth: a detached pane cancels", cancelled == .cancel)
    }

    private static func limitsChecks(_ check: (String, Bool) -> Void) {
        check(
            "browser limits: downloads are explained",
            BrowserLimitations.detail.contains("Downloads folder")
        )
        check(
            "browser limits: popups are explained",
            BrowserLimitations.detail.contains("click")
        )
        check(
            "browser limits: passkeys are explained",
            BrowserLimitations.detail.contains("passkeys")
        )
        check(
            "browser limits: the default browser is offered",
            BrowserLimitations.openExternalTitle.contains("Default Browser")
        )

        let page = FakeBrowserPage()
        let directory = URL(fileURLWithPath: "/tmp/daVinci-download-ui", isDirectory: true)
        let model = BrowserDownloadsModel(
            destination: BrowserDownloadDestination(directory: directory, fileExists: { _ in false })
        )
        var revealed: [URL] = []
        let pane = BrowserPaneController(
            page: page,
            openExternal: { _ in true },
            revealInFinder: { urls in
                revealed = urls
                return true
            },
            downloads: model
        )

        check("browser limits: the notice starts visible", pane.isLimitsNoticeVisible)
        check("browser limits: the notice is in the pane", !pane.view.limitsBar.isHidden)
        check(
            "browser limits: the pane shows the text",
            pane.view.limitsLabel.stringValue == BrowserLimitations.detail
        )
        check("browser limits: no download bar before a download", pane.view.downloadsBar.isHidden)

        let id = model.begin(
            filename: "report.pdf",
            destination: directory.appendingPathComponent("report.pdf")
        )
        check("browser limits: a download shows the bar", !pane.view.downloadsBar.isHidden)
        check(
            "browser limits: the destination is visible",
            pane.view.downloadsDestinationLabel.stringValue == model.destination.displayPath
        )
        check(
            "browser limits: the download summary is visible",
            pane.view.downloadsSummaryLabel.stringValue == "Downloading report.pdf"
        )

        check("browser limits: reveal reaches the folder while downloading", pane.revealDownloads())
        check("browser limits: reveal uses the folder while downloading", revealed == [directory])

        model.finish(id)
        check(
            "browser limits: the finished summary is visible",
            pane.view.downloadsSummaryLabel.stringValue == "report.pdf saved"
        )
        check("browser limits: reveal reaches the finished file", pane.revealDownloads())
        check(
            "browser limits: reveal uses the finished file",
            revealed == [directory.appendingPathComponent("report.pdf")]
        )

        pane.dismissLimitsNotice()
        check("browser limits: dismiss hides the notice", !pane.isLimitsNoticeVisible)
        check("browser limits: dismiss hides the bar", pane.view.limitsBar.isHidden)
    }

    private static func restoreChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let pane = BrowserPaneController(page: page, openExternal: { _ in true })
        _ = pane.navigate(to: "localhost:5173/app")
        pane.setZoom(BrowserZoom.increased(1.0))
        let profileID = UUID()
        pane.setProfileSelection(.persistent(profileID))

        let state = pane.snapshotState()
        check("browser restore: snapshot keeps the URL", state.url?.absoluteString == "http://localhost:5173/app")
        check("browser restore: snapshot keeps the zoom", state.zoom == BrowserZoom.step)
        check("browser restore: snapshot keeps the profile", state.profileSelection == .persistent(profileID))

        let restoredPage = FakeBrowserPage()
        let restored = BrowserPaneController(page: restoredPage, openExternal: { _ in true })
        restored.restore(state)
        check("browser restore: reloads the saved URL", restoredPage.loads.last?.absoluteString == "http://localhost:5173/app")
        check("browser restore: reapplies the zoom", restoredPage.pageZoom == BrowserZoom.step)
        check("browser restore: controller state keeps the zoom", restored.zoom == BrowserZoom.step)
        check("browser restore: reapplies the profile", restored.profileSelection == .persistent(profileID))
        check("browser restore: page receives the profile", restoredPage.profileSelection == .persistent(profileID))

        let loadsBefore = restoredPage.loads
        restored.restore(BrowserPaneState(url: nil, profileSelection: .privatePane))
        check("browser restore: an empty private pane drops the previous address",
              restoredPage.profileSelection == .privatePane && restored.currentURL == nil)
        check("browser restore: no request is replayed", restoredPage.loads == loadsBefore)

        let defaultPane = BrowserPaneController(page: FakeBrowserPage(), openExternal: { _ in true })
        check("browser profile: new panes use the shared store", defaultPane.profileSelection == .shared)
    }

    private static func crossProfileRestoreChecks(_ check: (String, Bool) -> Void) {
        let page = WebKitBrowserPage()
        let pane = BrowserPaneController(page: page, profileSelection: .privatePane)
        let url = URL(string: "about:blank")!
        _ = pane.load(url)
        check("browser restore: private page has a destination", pane.currentURL == url)

        // A blank restore must not start a request in the shared store.
        pane.restore(BrowserPaneState(url: nil, profileSelection: .shared))
        check("browser restore: blank state does not recreate WebKit", !page.hasCreatedWebView)
        check("browser restore: private address is gone",
              pane.snapshotState().url == nil && !pane.view.state.hasAddress)

        // WebKit need not preserve a fragment on about:blank. Use two distinct
        // loopback addresses; every check runs before either load can finish.
        let previous = URL(string: "http://127.0.0.1:9/previous")!
        _ = pane.load(previous)
        var observed: [URL] = []
        pane.onURLChange = { if let url = $0 { observed.append(url) } }
        let destination = URL(string: "http://127.0.0.1:9/saved")!
        pane.restore(BrowserPaneState(url: destination, profileSelection: .privatePane))
        check("browser restore: only the saved address is published",
              observed.last == destination && !observed.contains(previous))

        pane.setProfileSelection(.shared)
        check("browser profile: ordinary switches retain the destination", pane.currentURL == destination)
    }

    private static func reloadPolicyChecks(_ check: (String, Bool) -> Void) {
        let policy = BrowserReloadPolicy.standard
        check("browser retry: first delay is the initial delay", policy.delay(forAttempt: 0) == 0.5)
        check("browser retry: second delay doubles", policy.delay(forAttempt: 1) == 1.0)
        check("browser retry: third delay doubles again", policy.delay(forAttempt: 2) == 2.0)
        check("browser retry: delay is capped", policy.delay(forAttempt: 20) == policy.maximumDelay)
        check(
            "browser retry: a zero delay stays zero",
            BrowserReloadPolicy(initialDelay: 0).delay(forAttempt: 5) == 0
        )
        check(
            "browser retry: multiplier of one stays flat",
            BrowserReloadPolicy(initialDelay: 2, maximumDelay: 10, multiplier: 1).delay(forAttempt: 5) == 2
        )
        check(
            "browser retry: maximum is never below the initial delay",
            BrowserReloadPolicy(initialDelay: 4, maximumDelay: 1).maximumDelay == 4
        )
    }

    private static func navigationFailureChecks(_ check: (String, Bool) -> Void) {
        let refused = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotConnectToHost
        )
        check(
            "browser retry: refused connection is retriable",
            BrowserNavigationFailure.kind(for: refused) == .connectionRefused
        )
        let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        check(
            "browser retry: a timeout is not retried",
            BrowserNavigationFailure.kind(for: timedOut) == .other
        )
        let other = NSError(domain: "BrowserPaneChecks", code: 1)
        check(
            "browser retry: a non-network error is not retried",
            BrowserNavigationFailure.kind(for: other) == .other
        )

        let url = URL(string: "http://localhost:3000")!
        let failure = BrowserNavigationFailure(url: url, error: refused)
        check("browser retry: failure keeps its URL", failure.url == url)
        check("browser retry: failure maps its kind", failure.kind == .connectionRefused)

        check(
            "browser retry: localhost is loopback",
            BrowserAddress.isLoopback(URL(string: "http://localhost:3000")!)
        )
        check(
            "browser retry: 127.0.0.1 is loopback",
            BrowserAddress.isLoopback(URL(string: "http://127.0.0.1:8080")!)
        )
        check(
            "browser retry: IPv6 loopback is loopback",
            BrowserAddress.isLoopback(URL(string: "http://[::1]:9000")!)
        )
        check(
            "browser retry: a remote host is not loopback",
            !BrowserAddress.isLoopback(URL(string: "https://example.com")!)
        )
        check(
            "browser retry: a localhost lookalike is not loopback",
            !BrowserAddress.isLoopback(URL(string: "https://localhost.example.com")!)
        )
    }

    private static func profileRetryChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let scheduler = FakeReloadScheduler()
        let pane = BrowserPaneController(
            page: page,
            openExternal: { _ in true },
            reloadScheduler: scheduler
        )
        page.failLoads = true
        let url = URL(string: "http://localhost:3000")!
        _ = pane.load(url)
        pane.setProfileSelection(.shared)
        check("browser profile: reselecting preserves the retry",
              pane.isRetrying && scheduler.activeCount == 1)

        for selection in [BrowserProfileSelection.privatePane, .persistent(UUID())] {
            let loads = page.loads.count
            pane.setProfileSelection(selection)
            check("browser profile: switching cancels the prior retry",
                  !pane.isRetrying && scheduler.activeCount == 0)
            scheduler.fireLast()
            check("browser profile: no stale retry reaches the new store", page.loads.count == loads)

            _ = pane.load(url)
            check("browser profile: new failures restart at the initial delay",
                  scheduler.activeCount == 1 && scheduler.entries.last?.delay == 0.5)
        }
    }

    private static func reloadRetryChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let scheduler = FakeReloadScheduler()
        let pane = BrowserPaneController(
            page: page,
            openExternal: { _ in true },
            reloadScheduler: scheduler
        )

        page.failLoads = true
        check(
            "browser retry: loopback refusal begins retrying",
            pane.load(URL(string: "http://localhost:3000")!) && pane.isRetrying
        )
        check("browser retry: one retry is scheduled", scheduler.count == 1)
        check("browser retry: the first retry waits", scheduler.entries.last?.delay == 0.5)
        check("browser retry: the first attempt loaded", page.loads.count == 1)

        scheduler.fireLast()
        check("browser retry: the retry loads again", page.loads.count == 2)
        check("browser retry: the second delay doubles", scheduler.entries.last?.delay == 1.0)
        check("browser retry: the pane is still retrying", pane.isRetrying)

        page.failLoads = false
        scheduler.fireLast()
        check("browser retry: success stops retrying", !pane.isRetrying)
        check("browser retry: success schedules nothing", scheduler.activeCount == 0)
        check(
            "browser retry: success shows the page",
            pane.currentURL?.absoluteString == "http://localhost:3000"
        )

        let remotePage = FakeBrowserPage()
        let remoteScheduler = FakeReloadScheduler()
        let remote = BrowserPaneController(
            page: remotePage,
            openExternal: { _ in true },
            reloadScheduler: remoteScheduler
        )
        remotePage.failLoads = true
        _ = remote.load(URL(string: "https://example.com")!)
        check("browser retry: a remote refusal does not retry", !remote.isRetrying)
        check("browser retry: a remote refusal schedules nothing", remoteScheduler.count == 0)

        let otherPage = FakeBrowserPage()
        let otherScheduler = FakeReloadScheduler()
        let other = BrowserPaneController(
            page: otherPage,
            openExternal: { _ in true },
            reloadScheduler: otherScheduler
        )
        otherPage.failLoads = true
        otherPage.failKind = .other
        _ = other.load(URL(string: "http://localhost:3000")!)
        check("browser retry: a non-connection failure does not retry", !other.isRetrying)
        check("browser retry: a non-connection failure schedules nothing", otherScheduler.count == 0)

        let cancelPage = FakeBrowserPage()
        let cancelScheduler = FakeReloadScheduler()
        let cancel = BrowserPaneController(
            page: cancelPage,
            openExternal: { _ in true },
            reloadScheduler: cancelScheduler
        )
        cancelPage.failLoads = true
        _ = cancel.load(URL(string: "http://localhost:3000")!)
        cancel.reload()
        check("browser retry: manual reload cancels the pending retry", !cancel.isRetrying)
        check("browser retry: manual reload cancels the timer", cancelScheduler.activeCount == 0)

        let successPage = FakeBrowserPage()
        let successScheduler = FakeReloadScheduler()
        let success = BrowserPaneController(
            page: successPage,
            openExternal: { _ in true },
            reloadScheduler: successScheduler
        )
        successPage.failLoads = true
        _ = success.load(URL(string: "http://localhost:3000")!)
        successPage.simulateNavigationSuccess()
        check("browser retry: a later success stops retrying", !success.isRetrying)
        check("browser retry: a later success cancels the timer", successScheduler.activeCount == 0)
    }

    private static func reloadRetryVisibilityChecks(_ check: (String, Bool) -> Void) {
        let page = FakeBrowserPage()
        let scheduler = FakeReloadScheduler()
        let pane = BrowserPaneController(
            page: page,
            openExternal: { _ in true },
            reloadScheduler: scheduler
        )

        page.failLoads = true
        _ = pane.load(URL(string: "http://localhost:3000")!)
        check("browser retry: a visible pane has a pending retry", scheduler.activeCount == 1)

        pane.isVisible = false
        check("browser retry: hiding cancels the timer", scheduler.activeCount == 0)
        check("browser retry: hiding keeps the pending URL", pane.isRetrying)
        check("browser retry: hiding does not load again", page.loads.count == 1)

        pane.isVisible = true
        check("browser retry: showing resumes the retry", scheduler.activeCount == 1)
        check("browser retry: showing retries immediately", scheduler.entries.last?.delay == 0)

        let loadsBefore = page.loads.count
        scheduler.fireLast()
        check("browser retry: the resumed retry loads", page.loads.count == loadsBefore + 1)
        check("browser retry: a failed resume schedules again", scheduler.activeCount == 1)

        pane.isVisible = false
        check("browser retry: hiding again cancels the timer", scheduler.activeCount == 0)
    }
}

@MainActor
private final class FakeBrowserPage: BrowserPage {
    let view = NSView()

    var currentURL: URL?
    var title: String? = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var isInspectable = true

    var pageZoom: Double = 1.0

    var onStateChange: (() -> Void)?
    var onProcessTerminated: (() -> Void)?
    var onNavigationFailure: ((BrowserNavigationFailure) -> Void)?
    var onNavigationSuccess: (() -> Void)?
    var onPopupRequest: ((BrowserPopupRequest) -> Void)?
    var onAuthenticationRequest:
        ((BrowserHTTPAuthChallenge, @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void) -> Void)?
    var downloadHandler: BrowserDownloadHandler?
    var profileSelection: BrowserProfileSelection = .shared
    var profileSelectionChanges = 0

    func setProfileSelection(_ selection: BrowserProfileSelection) {
        profileSelection = selection
        profileSelectionChanges += 1
    }

    func prepareProfileForRestore(_ selection: BrowserProfileSelection) {
        currentURL = nil
        setProfileSelection(selection)
        onStateChange?()
    }

    var loads: [URL] = []
    var backCount = 0
    var forwardCount = 0
    var reloadCount = 0
    var stopCount = 0
    var findCalls: [(query: String, forward: Bool)] = []
    var findResult = true
    var failLoads = false
    var failKind: BrowserNavigationFailure.Kind = .connectionRefused

    func load(_ url: URL) {
        loads.append(url)
        if failLoads {
            onNavigationFailure?(BrowserNavigationFailure(url: url, kind: failKind))
        } else {
            currentURL = url
            onNavigationSuccess?()
        }
        onStateChange?()
    }

    func goBack() {
        backCount += 1
        onStateChange?()
    }

    func goForward() {
        forwardCount += 1
        onStateChange?()
    }

    func reload() {
        reloadCount += 1
        onStateChange?()
    }

    func stopLoading() {
        stopCount += 1
        onStateChange?()
    }

    func find(
        _ query: String,
        forward: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        findCalls.append((query, forward))
        completion(findResult)
    }

    func notifyStateChange() {
        onStateChange?()
    }

    func simulateProcessTermination() {
        onProcessTerminated?()
    }

    func simulateNavigationSuccess() {
        onNavigationSuccess?()
        onStateChange?()
    }

    func simulatePopup(_ url: URL, userInitiated: Bool) {
        guard let request = BrowserPopupPolicy.request(
            url: url,
            userInitiated: userInitiated,
            sourceHost: currentURL?.host
        ) else {
            return
        }
        onPopupRequest?(request)
    }

    func simulateAuthentication(
        _ prompt: BrowserHTTPAuthChallenge,
        completion: @escaping @MainActor @Sendable (BrowserHTTPAuthDecision) -> Void
    ) {
        onAuthenticationRequest?(prompt, completion)
    }
}

@MainActor
private final class FakeReloadTimer: BrowserReloadTimer {
    enum State {
        case pending
        case fired
        case cancelled
    }

    var state: State = .pending

    func cancel() {
        state = .cancelled
    }
}

@MainActor
private final class FakeReloadScheduler: BrowserReloadScheduling {
    struct Entry {
        let delay: TimeInterval
        let fire: @MainActor () -> Void
        let timer: FakeReloadTimer
    }

    private(set) var entries: [Entry] = []

    var count: Int { entries.count }

    var activeCount: Int {
        entries.filter { $0.timer.state == .pending }.count
    }

    @discardableResult
    func schedule(
        after delay: TimeInterval,
        fire: @escaping @MainActor () -> Void
    ) -> BrowserReloadTimer {
        let timer = FakeReloadTimer()
        entries.append(Entry(delay: delay, fire: fire, timer: timer))
        return timer
    }

    func fireLast() {
        guard let index = entries.lastIndex(where: { $0.timer.state == .pending }) else {
            return
        }
        entries[index].timer.state = .fired
        entries[index].fire()
    }
}
