import AppKit
import Foundation

/// One readable page: its address, title and bounded text.
public struct BrowserPageReading: Equatable, Sendable {
    public let url: String
    public let title: String
    public let text: String
    public let truncated: Bool

    public init(url: String, title: String, text: String, truncated: Bool) {
        self.url = url
        self.title = title
        self.text = text
        self.truncated = truncated
    }
}

/// One link on a page. `index` is one-based and matches the order used by
/// `BrowserPageAgentControl.click(index:)`.
public struct BrowserPageLink: Equatable, Sendable {
    public let index: Int
    public let text: String
    public let href: String

    public init(index: Int, text: String, href: String) {
        self.index = index
        self.text = text
        self.href = href
    }
}

/// The links on a page, bounded by the requested limit.
public struct BrowserPageLinks: Equatable, Sendable {
    public let url: String
    public let title: String
    public let links: [BrowserPageLink]
    public let truncated: Bool

    public init(url: String, title: String, links: [BrowserPageLink], truncated: Bool) {
        self.url = url
        self.title = title
        self.links = links
        self.truncated = truncated
    }
}

/// What a click, type or navigation did on the page.
public struct BrowserPageActionOutcome: Equatable, Sendable {
    public let url: String
    public let title: String
    public let tag: String?
    public let submitted: Bool

    public init(url: String, title: String, tag: String? = nil, submitted: Bool = false) {
        self.url = url
        self.title = title
        self.tag = tag
        self.submitted = submitted
    }
}

/// A PNG capture of a page with its pixel dimensions.
public struct BrowserPageCapture: Equatable, Sendable {
    public let pngData: Data
    public let width: Int
    public let height: Int

    public init(pngData: Data, width: Int, height: Int) {
        self.pngData = pngData
        self.width = width
        self.height = height
    }
}

/// Failure modes of the browser page engine. The agent layer maps these to
/// protocol errors without leaking script text or page content.
public enum BrowserPageAgentError: Error, Equatable, Sendable {
    case pageUnavailable
    case invalidArgument(String)
    case invalidSelector
    case elementNotFound
    case notEditable
    case scriptFailed
    case captureFailed
    case captureTooLarge
    case navigationRejected
}

/// A page that can run agent control scripts and produce a capture.
@MainActor
public protocol BrowserPageAgentEvaluating: AnyObject {
    func evaluateAgentScript(_ script: String, arguments: [String: Any]) async throws -> Any?
    func captureAgentSnapshot(maxEdge: Int) async throws -> BrowserPageCapture
}

/// The engine behind agent page control. Every operation runs in an isolated
/// content world through the supplied evaluator, adds no script message
/// handler and gives page content no way back into native code.
@MainActor
public final class BrowserPageAgentControl {
    public typealias Evaluator = @MainActor (String, [String: Any]) async throws -> Any?
    public typealias Snapshotter = @MainActor (Int) async throws -> BrowserPageCapture
    public typealias Navigator = @MainActor (URL) async throws -> Void

    public static let defaultReadCharacters = 8_000
    public static let maximumReadCharacters = 32_000
    public static let defaultLinkLimit = 100
    public static let maximumLinkLimit = 500
    public static let defaultCaptureEdge = 1_024
    public static let maximumCaptureEdge = 4_096
    public static let maximumLinkTextCharacters = 500
    public static let maximumCapturePNGBytes = 180 * 1_024

    private let evaluate: Evaluator
    private let snapshot: Snapshotter
    private let navigate: Navigator

    public init(evaluate: @escaping Evaluator, snapshot: @escaping Snapshotter, navigate: @escaping Navigator) {
        self.evaluate = evaluate
        self.snapshot = snapshot
        self.navigate = navigate
    }

    public func read(maxCharacters: Int = BrowserPageAgentControl.defaultReadCharacters) async throws -> BrowserPageReading {
        guard maxCharacters >= 1, maxCharacters <= Self.maximumReadCharacters else {
            throw BrowserPageAgentError.invalidArgument("maxCharacters")
        }
        let value = try await run(Self.readScript, arguments: ["maxCharacters": maxCharacters])
        guard let object = value as? [String: Any],
              let url = object["url"] as? String,
              let title = object["title"] as? String,
              let text = object["text"] as? String,
              let truncated = object["truncated"] as? Bool
        else {
            throw BrowserPageAgentError.scriptFailed
        }
        return BrowserPageReading(url: url, title: title, text: text, truncated: truncated)
    }

    public func links(limit: Int = BrowserPageAgentControl.defaultLinkLimit) async throws -> BrowserPageLinks {
        guard limit >= 1, limit <= Self.maximumLinkLimit else {
            throw BrowserPageAgentError.invalidArgument("limit")
        }
        let value = try await run(Self.linksScript, arguments: ["limit": limit])
        guard let object = value as? [String: Any],
              let url = object["url"] as? String,
              let title = object["title"] as? String,
              let rawLinks = object["links"] as? [[String: Any]],
              let truncated = object["truncated"] as? Bool
        else {
            throw BrowserPageAgentError.scriptFailed
        }
        var links: [BrowserPageLink] = []
        links.reserveCapacity(rawLinks.count)
        for (offset, raw) in rawLinks.enumerated() {
            guard let href = raw["href"] as? String else { continue }
            let text = raw["text"] as? String ?? ""
            links.append(BrowserPageLink(index: offset + 1, text: text, href: href))
        }
        return BrowserPageLinks(url: url, title: title, links: links, truncated: truncated)
    }

    public func click(selector: String) async throws -> BrowserPageActionOutcome {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1_024 else {
            throw BrowserPageAgentError.invalidArgument("selector")
        }
        return try await clickOutcome(Self.clickSelectorScript, arguments: ["selector": trimmed])
    }

    public func click(text: String) async throws -> BrowserPageActionOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512 else {
            throw BrowserPageAgentError.invalidArgument("text")
        }
        return try await clickOutcome(Self.clickTextScript, arguments: ["text": trimmed])
    }

    public func click(index: Int) async throws -> BrowserPageActionOutcome {
        guard index >= 1, index <= 10_000 else {
            throw BrowserPageAgentError.invalidArgument("index")
        }
        return try await clickOutcome(Self.clickIndexScript, arguments: ["index": index])
    }

    public func type(
        selector: String,
        text: String,
        clear: Bool = true,
        submit: Bool = false
    ) async throws -> BrowserPageActionOutcome {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1_024 else {
            throw BrowserPageAgentError.invalidArgument("selector")
        }
        guard text.count <= 32_000 else {
            throw BrowserPageAgentError.invalidArgument("text")
        }
        let value = try await run(
            Self.typeScript,
            arguments: [
                "selector": trimmed,
                "text": text,
                "clear": clear,
                "submit": submit,
            ]
        )
        guard let object = value as? [String: Any],
              let url = object["url"] as? String,
              let title = object["title"] as? String,
              let tag = object["tag"] as? String,
              let submitted = object["submitted"] as? Bool
        else {
            throw BrowserPageAgentError.scriptFailed
        }
        return BrowserPageActionOutcome(url: url, title: title, tag: tag, submitted: submitted)
    }

    public func navigate(to url: URL) async throws -> BrowserPageActionOutcome {
        guard Self.allows(url) else {
            throw BrowserPageAgentError.navigationRejected
        }
        do {
            try await navigate(url)
        } catch let error as BrowserPageAgentError {
            throw error
        } catch {
            throw BrowserPageAgentError.navigationRejected
        }
        return BrowserPageActionOutcome(url: url.absoluteString, title: "")
    }

    /// Agent navigation stays on the web: HTTP(S) with a host, or `about:`.
    /// A page can never steer this engine to a local file or script scheme.
    public static func allows(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        return !(url.host ?? "").isEmpty
    }

    public func capture(maxEdge: Int = BrowserPageAgentControl.defaultCaptureEdge) async throws -> BrowserPageCapture {
        guard maxEdge >= 1, maxEdge <= Self.maximumCaptureEdge else {
            throw BrowserPageAgentError.invalidArgument("maxEdge")
        }
        return try await snapshot(maxEdge)
    }

    private func clickOutcome(_ script: String, arguments: [String: Any]) async throws -> BrowserPageActionOutcome {
        let value = try await run(script, arguments: arguments)
        guard let object = value as? [String: Any],
              let url = object["url"] as? String,
              let title = object["title"] as? String,
              let tag = object["tag"] as? String
        else {
            throw BrowserPageAgentError.scriptFailed
        }
        return BrowserPageActionOutcome(url: url, title: title, tag: tag)
    }

    private func run(_ script: String, arguments: [String: Any]) async throws -> Any? {
        do {
            return try await evaluate(script, arguments)
        } catch let error as BrowserPageAgentError {
            throw error
        } catch {
            throw Self.mapScriptError(error)
        }
    }

    private static func mapScriptError(_ error: Error) -> BrowserPageAgentError {
        let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            ?? error.localizedDescription
        if message.contains("invalid selector") { return .invalidSelector }
        if message.contains("element not found") || message.contains("link not found") {
            return .elementNotFound
        }
        if message.contains("element is not editable") { return .notEditable }
        if message.contains("invalid argument") { return .invalidArgument(message) }
        return .scriptFailed
    }

    // MARK: - Scripts

    // Each body runs with `callAsyncJavaScript` in an isolated content world.
    // Scripts only read and act on the page document; they add no bridges.

    static let readScript = """
        const limit = Number(maxCharacters);
        if (!Number.isFinite(limit) || limit < 1) throw new Error("invalid argument");
        const root = document.body || document.documentElement;
        let text = root ? (typeof root.innerText === "string" ? root.innerText : (root.textContent || "")) : "";
        text = String(text).replace(/\\r\\n?/g, "\\n");
        const truncated = text.length > limit;
        if (truncated) {
            text = text.slice(0, limit);
            const last = text.charCodeAt(text.length - 1);
            if (last >= 0xD800 && last <= 0xDBFF) text = text.slice(0, -1);
        }
        return { url: String(location.href), title: String(document.title || ""), text: text, truncated: truncated };
        """

    static let linksScript = """
        const limitCount = Number(limit);
        if (!Number.isFinite(limitCount) || limitCount < 1) throw new Error("invalid argument");
        const anchors = Array.from(document.querySelectorAll("a[href]"));
        const links = [];
        let truncated = false;
        for (const anchor of anchors) {
            if (links.length >= limitCount) { truncated = true; break; }
            const rawHref = anchor.getAttribute("href");
            if (!rawHref) continue;
            let href;
            try { href = new URL(rawHref, document.baseURI).href; } catch (error) { continue; }
            let text = (anchor.innerText || anchor.textContent || anchor.getAttribute("aria-label") || anchor.title || "");
            text = String(text).replace(/\\s+/g, " ").trim().slice(0, 500);
            links.push({ index: links.length + 1, text: text, href: href });
        }
        if (!truncated && links.length < anchors.length) truncated = true;
        return { url: String(location.href), title: String(document.title || ""), links: links, truncated: truncated };
        """

    static let clickSelectorScript = """
        if (typeof selector !== "string" || !selector.trim()) throw new Error("invalid argument");
        let element;
        try { element = document.querySelector(selector); } catch (error) { throw new Error("invalid selector"); }
        if (!element) throw new Error("element not found");
        const tag = String(element.tagName || "element").toLowerCase();
        if (typeof element.scrollIntoView === "function") element.scrollIntoView({ block: "center", inline: "center" });
        if (typeof element.focus === "function") { try { element.focus({ preventScroll: true }); } catch (error) {} }
        if (typeof element.click === "function") {
            element.click();
        } else {
            element.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, view: window }));
        }
        return { url: String(location.href), title: String(document.title || ""), tag: tag };
        """

    static let clickTextScript = """
        if (typeof text !== "string" || !text.trim()) throw new Error("invalid argument");
        const wantedText = text.replace(/\\s+/g, " ").trim().toLowerCase();
        const candidates = Array.from(document.querySelectorAll(
            "a, button, summary, label, input, select, textarea, [role=button], [role=link], [role=tab], [role=menuitem], [onclick]"
        )).slice(0, 5000);
        const labelFor = element => {
            const raw = element.getAttribute("aria-label") || element.innerText || element.textContent
                || element.value || element.getAttribute("alt") || element.title || "";
            return String(raw).replace(/\\s+/g, " ").trim().toLowerCase();
        };
        const visible = element => {
            if (element.disabled) return false;
            const rects = element.getClientRects();
            return rects && rects.length > 0;
        };
        let match = null;
        for (const element of candidates) {
            if (!visible(element)) continue;
            if (labelFor(element) === wantedText) { match = element; break; }
        }
        if (!match) {
            for (const element of candidates) {
                if (!visible(element)) continue;
                if (labelFor(element).includes(wantedText)) { match = element; break; }
            }
        }
        if (!match) throw new Error("element not found");
        const tag = String(match.tagName || "element").toLowerCase();
        if (typeof match.scrollIntoView === "function") match.scrollIntoView({ block: "center", inline: "center" });
        if (typeof match.focus === "function") { try { match.focus({ preventScroll: true }); } catch (error) {} }
        if (typeof match.click === "function") {
            match.click();
        } else {
            match.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, view: window }));
        }
        return { url: String(location.href), title: String(document.title || ""), tag: tag };
        """

    static let clickIndexScript = """
        const position = Number(index);
        if (!Number.isFinite(position) || position < 1) throw new Error("invalid argument");
        const anchors = document.querySelectorAll("a[href]");
        const element = anchors[position - 1];
        if (!element) throw new Error("link not found");
        const tag = String(element.tagName || "element").toLowerCase();
        if (typeof element.scrollIntoView === "function") element.scrollIntoView({ block: "center", inline: "center" });
        if (typeof element.focus === "function") { try { element.focus({ preventScroll: true }); } catch (error) {} }
        if (typeof element.click === "function") {
            element.click();
        } else {
            element.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, view: window }));
        }
        return { url: String(location.href), title: String(document.title || ""), tag: tag };
        """

    static let typeScript = """
        if (typeof selector !== "string" || !selector.trim()) throw new Error("invalid argument");
        if (typeof text !== "string") throw new Error("invalid argument");
        let element;
        try { element = document.querySelector(selector); } catch (error) { throw new Error("invalid selector"); }
        if (!element) throw new Error("element not found");
        const tag = String(element.tagName || "element").toLowerCase();
        if (typeof element.scrollIntoView === "function") element.scrollIntoView({ block: "center", inline: "center" });
        if (typeof element.focus === "function") { try { element.focus({ preventScroll: true }); } catch (error) {} }
        const isInput = element instanceof HTMLInputElement;
        const isTextarea = element instanceof HTMLTextAreaElement;
        const editable = element.isContentEditable === true
            || element.getAttribute("contenteditable") === "" || element.getAttribute("contenteditable") === "true";
        if (isInput || isTextarea) {
            if (isInput && element.type === "file") throw new Error("element is not editable");
            const proto = isTextarea ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
            if (!setter) throw new Error("element is not editable");
            setter.call(element, clear ? text : String(element.value || "") + text);
            element.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
            element.dispatchEvent(new Event("change", { bubbles: true }));
        } else if (editable) {
            if (clear) {
                try {
                    const selection = window.getSelection();
                    const range = document.createRange();
                    range.selectNodeContents(element);
                    selection.removeAllRanges();
                    selection.addRange(range);
                    document.execCommand("delete");
                } catch (error) {
                    element.textContent = "";
                }
            }
            let inserted = false;
            try { inserted = document.execCommand("insertText", false, text); } catch (error) { inserted = false; }
            if (!inserted) element.textContent = (clear ? "" : String(element.textContent || "")) + text;
            element.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: text }));
            element.dispatchEvent(new Event("change", { bubbles: true }));
        } else {
            throw new Error("element is not editable");
        }
        let submitted = false;
        if (submit === true) {
            const form = element.form || element.closest("form");
            if (form && typeof form.requestSubmit === "function") {
                form.requestSubmit();
                submitted = true;
            } else {
                const event = new KeyboardEvent("keydown", {
                    key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true
                });
                element.dispatchEvent(event);
                element.dispatchEvent(new KeyboardEvent("keyup", { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true }));
                submitted = true;
            }
        }
        return { url: String(location.href), title: String(document.title || ""), tag: tag, submitted: submitted };
        """

    enum BrowserPageImageEncoder {
        static func downscale(_ image: CGImage, maxEdge: Int) -> CGImage {
            let longest = max(image.width, image.height)
            guard maxEdge > 0, maxEdge < longest else { return image }
            let factor = Double(maxEdge) / Double(longest)
            let width = max(1, Int((Double(image.width) * factor).rounded()))
            let height = max(1, Int((Double(image.height) * factor).rounded()))
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return image
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage() ?? image
        }

        static func pngData(_ image: CGImage) -> Data? {
            let rep = NSBitmapImageRep(cgImage: image)
            rep.size = NSSize(width: image.width, height: image.height)
            return rep.representation(using: .png, properties: [:])
        }

        static func capture(_ image: NSImage, maxEdge: Int, maximumBytes: Int) -> BrowserPageCapture? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  cg.width > 0, cg.height > 0
            else {
                return nil
            }
            let requested = max(1, min(maxEdge, max(cg.width, cg.height)))
            var edge = requested
            while edge >= 1 {
                let scaled = downscale(cg, maxEdge: edge)
                guard let png = pngData(scaled) else { return nil }
                if png.count <= maximumBytes {
                    return BrowserPageCapture(pngData: png, width: scaled.width, height: scaled.height)
                }
                if edge == 1 { break }
                edge = max(1, edge * 3 / 4)
            }
            return nil
        }
    }
}
