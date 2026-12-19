import AppKit
@testable import DaVinciKit
import Darwin
import Foundation
import TerminalView

/// Verifies terminal clipboard writes (OSC 52 and Kitty clipboard protocol):
/// bounds, MIME allowlist, pasteboard delivery, local-only trust rules and
/// live-daemon round trip.
@MainActor
enum ClipboardChecks {
    static func run(_ check: (String, Bool) -> Void) {
        validationChecks(check)
        pasteboardChecks(check)
        trustChecks(check)
        localAttachOptInChecks(check)
        if ProcessInfo.processInfo.environment["DAVINCI_LIVE_TEST"] == "1" {
            liveDaemonChecks(check)
        }
    }

    private static func validationChecks(_ check: (String, Bool) -> Void) {
        let plain = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("hello".utf8))]
        )
        check("clipboard: valid text/plain resolves to a string write", plain?.action == .write(plainText: "hello", html: nil))

        let utf8Param = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain; charset=utf-8", data: Data("café".utf8))]
        )
        check("clipboard: text/plain with UTF-8 charset is accepted", utf8Param?.action == .write(plainText: "café", html: nil))

        let multipart = TerminalClipboardWrite(
            location: .standard,
            parts: [
                TerminalClipboardPart(mime: "text/plain", data: Data("plain".utf8)),
                TerminalClipboardPart(mime: "text/html", data: Data("<b>bold</b>".utf8)),
            ]
        )
        check(
            "clipboard: multi-part plain and html resolve atomically",
            multipart?.action == .write(plainText: "plain", html: "<b>bold</b>")
        )

        let clear = TerminalClipboardWrite(location: .standard, parts: [])
        check("clipboard: empty parts resolve to clear", clear?.isClear == true && clear?.action == .clear)

        // Non-standard locations never write NSPasteboard.general on macOS.
        let primary = TerminalClipboardWrite(
            location: .primary,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("x".utf8))]
        )
        let selection = TerminalClipboardWrite(
            location: .selection,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("x".utf8))]
        )
        check("clipboard: primary and selection locations are ignored", primary?.action == nil && selection?.action == nil)

        // Oversized payloads, excess parts and malformed MIME types are refused.
        let maxData = Data(repeating: 0x61, count: TerminalClipboardWrite.maxTotalBytes - "text/plain".utf8.count)
        check(
            "clipboard: exact 64 KiB boundary is accepted",
            TerminalClipboardWrite(
                location: .standard,
                parts: [TerminalClipboardPart(mime: "text/plain", data: maxData)]
            ) != nil
        )
        let overData = Data(repeating: 0x61, count: TerminalClipboardWrite.maxTotalBytes - "text/plain".utf8.count + 1)
        check(
            "clipboard: payload above 64 KiB is refused",
            TerminalClipboardWrite(
                location: .standard,
                parts: [TerminalClipboardPart(mime: "text/plain", data: overData)]
            ) == nil
        )
        let tooManyParts = (0...TerminalClipboardWrite.maxParts).map { _ in
            TerminalClipboardPart(mime: "text/plain", data: Data("a".utf8))
        }
        check(
            "clipboard: more than 8 parts is refused",
            TerminalClipboardWrite(location: .standard, parts: tooManyParts) == nil
        )
        let longMime = String(repeating: "a", count: TerminalClipboardWrite.maxMimeBytes + 1)
        check(
            "clipboard: MIME above 128 bytes is refused",
            TerminalClipboardWrite(
                location: .standard,
                parts: [TerminalClipboardPart(mime: longMime, data: Data("a".utf8))]
            ) == nil
        )
        check(
            "clipboard: empty and control-character MIMEs are refused",
            TerminalClipboardWrite(location: .standard, parts: [TerminalClipboardPart(mime: "", data: Data("a".utf8))]) == nil
                && TerminalClipboardWrite(location: .standard, parts: [TerminalClipboardPart(mime: "text/plain\n", data: Data("a".utf8))]) == nil
                && TerminalClipboardWrite(location: .standard, parts: [TerminalClipboardPart(mime: "text/\0plain", data: Data("a".utf8))]) == nil
        )

        // Malformed UTF-8, non-UTF-8 charsets and file promises are refused.
        let badUtf8 = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data([0xFF, 0xFE]))]
        )
        let badCharset = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain; charset=utf-16", data: Data("hi".utf8))]
        )
        let filePromise = TerminalClipboardWrite(
            location: .standard,
            parts: [
                TerminalClipboardPart(mime: "text/uri-list", data: Data("file:///etc/passwd\r\n".utf8)),
                TerminalClipboardPart(mime: "public.file-url", data: Data("file:///etc/passwd".utf8)),
            ]
        )
        check("clipboard: invalid UTF-8 is refused", badUtf8?.action == nil)
        check("clipboard: non-UTF-8 charset is refused", badCharset?.action == nil)
        check("clipboard: URI lists and file promises are refused", filePromise?.action == nil)
    }

    private static func pasteboardChecks(_ check: (String, Bool) -> Void) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        guard let textWrite = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("osc52-text".utf8))]
        ) else {
            check("clipboard: text write constructs", false)
            return
        }
        check("clipboard: plain write succeeds on pasteboard", Clipboard.apply(textWrite, to: pasteboard))
        check("clipboard: pasteboard receives OSC 52 text", pasteboard.string(forType: .string) == "osc52-text")

        // A refused write must leave existing pasteboard contents untouched.
        if let invalid = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data([0xFF, 0xFE]))]
        ) {
            check("clipboard: malformed UTF-8 returns false", !Clipboard.apply(invalid, to: pasteboard))
            check("clipboard: malformed write preserves previous pasteboard", pasteboard.string(forType: .string) == "osc52-text")
        }

        if let multi = TerminalClipboardWrite(
            location: .standard,
            parts: [
                TerminalClipboardPart(mime: "text/plain", data: Data("rich".utf8)),
                TerminalClipboardPart(mime: "text/html", data: Data("<em>rich</em>".utf8)),
            ]
        ) {
            check("clipboard: multi-part write succeeds", Clipboard.apply(multi, to: pasteboard))
            check(
                "clipboard: pasteboard receives both text and html",
                pasteboard.string(forType: .string) == "rich" && pasteboard.string(forType: .html) == "<em>rich</em>"
            )
        }

        if let clear = TerminalClipboardWrite(location: .standard, parts: []) {
            check("clipboard: clear write succeeds", Clipboard.apply(clear, to: pasteboard))
            check("clipboard: clear empties pasteboard string", pasteboard.string(forType: .string) == nil)
        }
    }

    private static func trustChecks(_ check: (String, Bool) -> Void) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        guard let client = try? DavinciClient(onWake: {}),
              let write = TerminalClipboardWrite(
                  location: .standard,
                  parts: [TerminalClipboardPart(mime: "text/plain", data: Data("from-pane".utf8))]
              )
        else {
            check("clipboard: pane trust fixture allocates", false)
            return
        }

        let pane = TerminalPaneView(client: client)
        pane.clipboardWriter = { Clipboard.apply($0, to: pasteboard) }

        // Detached view (streamID == 0) never writes the pasteboard.
        check("clipboard: detached pane refuses clipboard write", !pane.deliverClipboardWrite(write))
        check("clipboard: detached refusal leaves pasteboard empty", pasteboard.string(forType: .string) == nil)

        // Attached local visible view writes the pasteboard.
        pane.begin(streamID: 1)
        check("clipboard: attached local visible pane writes pasteboard", pane.deliverClipboardWrite(write))
        check("clipboard: pane delivered text to pasteboard", pasteboard.string(forType: .string) == "from-pane")

        // Hidden / background view refuses without clobbering the pasteboard.
        pane.isHidden = true
        if let background = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("hidden".utf8))]
        ) {
            check("clipboard: hidden pane refuses clipboard write", !pane.deliverClipboardWrite(background))
            check("clipboard: hidden refusal preserves pasteboard", pasteboard.string(forType: .string) == "from-pane")
        }
        pane.isHidden = false

        // Remote sessions always disable clipboard writes.
        pane.allowsClipboardWrites = false
        if let remoteWrite = TerminalClipboardWrite(
            location: .standard,
            parts: [TerminalClipboardPart(mime: "text/plain", data: Data("remote".utf8))]
        ) {
            check("clipboard: disabled pane refuses clipboard write", !pane.deliverClipboardWrite(remoteWrite))
            check("clipboard: disabled refusal preserves pasteboard", pasteboard.string(forType: .string) == "from-pane")
        }

        if let localSession = try? TerminalWindowSession(endpoint: .local),
           let host = MachineHost(rawValue: "guest@example.test"),
           let remoteSession = try? TerminalWindowSession(endpoint: .remote(host))
        {
            check("clipboard: local session enables clipboard writes", localSession.paneView.allowsClipboardWrites)
            check("clipboard: remote session disables clipboard writes", !remoteSession.paneView.allowsClipboardWrites)
        } else {
            check("clipboard: sessions allocate for trust check", false)
        }
    }

    private static func localAttachOptInChecks(_ check: (String, Bool) -> Void) {
        let server: TemporaryDaemon
        do {
            server = try TemporaryDaemon()
        } catch {
            check("clipboard: temporary daemon starts", false)
            return
        }
        defer { server.stop() }

        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: server.path)
            let created = try client.request(method: "window.create")
            let paneID = created["pane_id"] as? String ?? ""
            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )
            let deadline = Date().addingTimeInterval(2)
            while server.clipboardOptIn(for: paneID) == nil, Date() < deadline {
                usleep(20_000)
            }
            check("clipboard: local attach opts in to clipboard_write", server.clipboardOptIn(for: paneID) == true)
            check("clipboard: empty queue returns nil", client.takeClipboardWrite(streamID: stream) == nil)
            try client.detach(streamID: stream)
        } catch {
            check("clipboard: local attach opt-in (\(error))", false)
        }
    }

    private static func liveDaemonChecks(_ check: (String, Bool) -> Void) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        do {
            let client = try DavinciClient(onWake: {})
            try client.connect(socketPath: TerminalDaemonLocator.selectedSocketPath())
            let created = try client.request(method: "window.create")
            guard let paneID = created["pane_id"] as? String else {
                check("clipboard: live daemon creates a pane", false)
                return
            }
            let stream = try client.attach(
                paneID: paneID,
                size: PaneViewSize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
            )
            let pane = TerminalPaneView(client: client)
            pane.clipboardWriter = { Clipboard.apply($0, to: pasteboard) }
            pane.begin(streamID: stream)

            let readyDeadline = Date().addingTimeInterval(3)
            while client.connectionState != 1, Date() < readyDeadline { usleep(20_000) }
            let frameDeadline = Date().addingTimeInterval(3)
            while pane.acquireFrame() == nil, Date() < frameDeadline { usleep(50_000) }
            usleep(300_000)

            // "SGVsbG8gZGFWaW5jaQ==" is base64 for "Hello daVinci".
            try client.sendText(streamID: stream, text: "printf '\\033]52;c;SGVsbG8gZGFWaW5jaQ==\\033\\\\'\r")
            let pasteDeadline = Date().addingTimeInterval(3)
            while pasteboard.string(forType: .string) != "Hello daVinci", Date() < pasteDeadline {
                pane.refresh()
                usleep(50_000)
            }
            check("clipboard: live OSC 52 script reaches macOS pasteboard", pasteboard.string(forType: .string) == "Hello daVinci")

            try client.detach(streamID: stream)
            if let revision = created["revision"] as? NSNumber {
                _ = try? client.request(
                    method: "pane.close",
                    params: ["pane_id": paneID, "expected_revision": revision.uint64Value]
                )
            }
        } catch {
            check("clipboard: live daemon probe (\(error))", false)
        }
    }
}
