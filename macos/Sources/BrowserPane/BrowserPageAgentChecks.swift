import AppKit
import Foundation
import WebKit

/// Checks for the browser page control engine (P30.4). Pure engine checks use
/// recorded evaluator results; the script checks load a local HTML fixture in
/// WebKit so the real JavaScript runs without a network.
@MainActor
enum BrowserPageAgentChecks {
    static func run(_ check: (String, Bool) -> Void) {
        engineChecks(check)
        liveScriptChecks(check)
        imageChecks(check)
    }

    private static func engineChecks(_ check: (String, Bool) -> Void) {
        var recordedScript = ""
        var recordedArguments: [String: Any] = [:]
        var valueToReturn: Any? = [
            "url": "https://example.com/a",
            "title": "Example",
            "text": "hello",
            "truncated": false,
        ]
        var errorToThrow: Error?
        var navigated: URL?
        var capturedEdge: Int?
        let sampleCapture = BrowserPageCapture(pngData: Data([1, 2, 3]), width: 10, height: 20)

        let control = BrowserPageAgentControl(
            evaluate: { script, arguments in
                recordedScript = script
                recordedArguments = arguments
                if let errorToThrow { throw errorToThrow }
                return valueToReturn
            },
            snapshot: { maxEdge in
                capturedEdge = maxEdge
                return sampleCapture
            },
            navigate: { url in
                navigated = url
            }
        )

        let reading = awaitValue { try await control.read(maxCharacters: 123) }
        if case .success(let value) = reading {
            check(
                "page agent: read returns text and bounded arguments",
                value.text == "hello" && value.truncated == false
                    && recordedArguments["maxCharacters"] as? Int == 123
                    && recordedScript == BrowserPageAgentControl.readScript
            )
        } else {
            check("page agent: read returns text and bounded arguments", false)
        }

        let badRead = awaitValue { try await control.read(maxCharacters: 0) }
        check(
            "page agent: read rejects an out-of-range limit",
            isInvalidArgument(badRead)
        )

        valueToReturn = [
            "url": "https://example.com/a",
            "title": "Example",
            "links": [
                ["index": 1, "text": "Docs", "href": "https://example.com/docs"],
                ["index": 2, "text": "News", "href": "https://example.com/news"],
            ],
            "truncated": true,
        ]
        let links = awaitValue { try await control.links(limit: 2) }
        if case .success(let value) = links {
            check(
                "page agent: links parse their indices and arguments",
                value.links.map(\.index) == [1, 2]
                    && value.links.first?.href == "https://example.com/docs"
                    && value.truncated
                    && recordedArguments["limit"] as? Int == 2
            )
        } else {
            check("page agent: links parse their indices and arguments", false)
        }
        check(
            "page agent: links rejects an invalid limit",
            isInvalidArgument(awaitValue { try await control.links(limit: 0) })
        )

        valueToReturn = [
            "url": "https://example.com/a",
            "title": "Example",
            "tag": "button",
        ]
        let clickSelector = awaitValue { try await control.click(selector: " #go ") }
        if case .success(let outcome) = clickSelector {
            check(
                "page agent: click selector trims and returns its tag",
                outcome.tag == "button" && recordedArguments["selector"] as? String == "#go"
            )
        } else {
            check("page agent: click selector trims and returns its tag", false)
        }

        let clickText = awaitValue { try await control.click(text: " Next ") }
        if case .success = clickText {
            check(
                "page agent: click text passes the trimmed text",
                recordedArguments["text"] as? String == "Next"
            )
        } else {
            check("page agent: click text passes the trimmed text", false)
        }

        let clickIndex = awaitValue { try await control.click(index: 2) }
        if case .success = clickIndex {
            check(
                "page agent: click index passes a one-based index",
                recordedArguments["index"] as? Int == 2
            )
        } else {
            check("page agent: click index passes a one-based index", false)
        }
        check(
            "page agent: click rejects a blank selector",
            isInvalidArgument(awaitValue { try await control.click(selector: "  ") })
        )
        check(
            "page agent: click rejects a zero index",
            isInvalidArgument(awaitValue { try await control.click(index: 0) })
        )

        errorToThrow = NSError(
            domain: "WKErrorDomain",
            code: 4,
            userInfo: ["WKJavaScriptExceptionMessage": "element not found"]
        )
        check(
            "page agent: a missing element maps to elementNotFound",
            isPageError(awaitValue { try await control.click(selector: "#missing") }, .elementNotFound)
        )
        errorToThrow = NSError(
            domain: "WKErrorDomain",
            code: 4,
            userInfo: ["WKJavaScriptExceptionMessage": "boom"]
        )
        check(
            "page agent: an unknown script failure stays generic",
            isPageError(awaitValue { try await control.read() }, .scriptFailed)
        )
        errorToThrow = nil

        valueToReturn = [
            "url": "https://example.com/a",
            "title": "Example",
            "tag": "input",
            "submitted": true,
        ]
        let typed = awaitValue {
            try await control.type(selector: "#q", text: "hello", clear: false, submit: true)
        }
        if case .success(let outcome) = typed {
            check(
                "page agent: type passes clear and submit and returns them",
                recordedArguments["selector"] as? String == "#q"
                    && recordedArguments["text"] as? String == "hello"
                    && recordedArguments["clear"] as? Bool == false
                    && recordedArguments["submit"] as? Bool == true
                    && outcome.submitted
            )
        } else {
            check("page agent: type passes clear and submit and returns them", false)
        }
        check(
            "page agent: type rejects a blank selector",
            isInvalidArgument(
                awaitValue { try await control.type(selector: " ", text: "x") }
            )
        )

        let navigatedResult = awaitValue {
            try await control.navigate(to: URL(string: "https://example.org/next")!)
        }
        if case .success(let outcome) = navigatedResult {
            check(
                "page agent: navigate forwards the URL to the pane",
                navigated?.absoluteString == "https://example.org/next"
                    && outcome.url == "https://example.org/next"
            )
        } else {
            check("page agent: navigate forwards the URL to the pane", false)
        }
        navigated = nil
        let rejectedNavigation = awaitValue {
            try await control.navigate(to: URL(string: "file:///etc/passwd")!)
        }
        check(
            "page agent: navigate rejects file and script schemes before the pane",
            isPageError(rejectedNavigation, .navigationRejected) && navigated == nil
        )
        let scriptNavigation = awaitValue {
            try await control.navigate(to: URL(string: "javascript:alert(1)")!)
        }
        check(
            "page agent: navigate rejects javascript URLs",
            isPageError(scriptNavigation, .navigationRejected) && navigated == nil
        )
        check(
            "page agent: allows only web and about navigation",
            BrowserPageAgentControl.allows(URL(string: "https://example.com")!)
                && BrowserPageAgentControl.allows(URL(string: "http://localhost:3000")!)
                && BrowserPageAgentControl.allows(URL(string: "about:blank")!)
                && !BrowserPageAgentControl.allows(URL(string: "file:///tmp/a")!)
                && !BrowserPageAgentControl.allows(URL(string: "data:text/html,hi")!)
                && !BrowserPageAgentControl.allows(URL(string: "https:///path")!)
        )

        let capture = awaitValue { try await control.capture(maxEdge: 64) }
        if case .success(let value) = capture {
            check(
                "page agent: capture returns the bounded snapshot",
                value == sampleCapture && capturedEdge == 64
            )
        } else {
            check("page agent: capture returns the bounded snapshot", false)
        }
        check(
            "page agent: capture rejects an invalid edge",
            isInvalidArgument(awaitValue { try await control.capture(maxEdge: 0) })
        )
    }

    private static func liveScriptChecks(_ check: (String, Bool) -> Void) {
        let configuration = WKWebViewConfiguration()
        let view = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            configuration: configuration
        )
        let html = """
            <html><head><title>Agent Test</title></head><body>
            <h1>Hello page</h1>
            <p>Some readable text.</p>
            <a id="one" href="#section">First link</a>
            <a id="two" href="https://example.com/two">Second link</a>
            <button id="btn" onclick="document.getElementById('out').textContent='clicked'">Press Me</button>
            <form id="f" onsubmit="event.preventDefault(); document.getElementById('submitted').textContent='yes'">
              <input id="q" type="text" value="old" oninput="document.getElementById('echo').textContent=this.value">
              <button id="sub" type="submit">Go</button>
            </form>
            <div id="out"></div><div id="submitted"></div><div id="echo"></div>
            <div id="edit" contenteditable="true">edit me</div>
            </body></html>
            """
        view.loadHTMLString(html, baseURL: URL(string: "https://agent.test/"))
        guard wait(10, { !view.isLoading && view.url != nil }) else {
            check("page agent live: fixture loads", false)
            return
        }
        check("page agent live: fixture loads", true)

        let control = BrowserPageAgentControl(
            evaluate: { script, arguments in
                try await evaluate(view, script, arguments: arguments)
            },
            snapshot: { _ in throw BrowserPageAgentError.captureFailed },
            navigate: { _ in }
        )

        let reading = awaitValue { try await control.read(maxCharacters: 10_000) }
        if case .success(let value) = reading {
            check(
                "page agent live: read sees the title, address and visible text",
                value.title == "Agent Test"
                    && value.url.hasPrefix("https://agent.test/")
                    && value.text.contains("Hello page")
                    && value.text.contains("First link")
                    && !value.truncated
            )
        } else {
            check("page agent live: read sees the title, address and visible text", false)
        }
        let short = awaitValue { try await control.read(maxCharacters: 5) }
        if case .success(let value) = short {
            check(
                "page agent live: read truncates at the requested length",
                value.truncated && value.text.count <= 5
            )
        } else {
            check("page agent live: read truncates at the requested length", false)
        }

        let links = awaitValue { try await control.links(limit: 10) }
        if case .success(let value) = links {
            check(
                "page agent live: links list both anchors with absolute URLs",
                value.links.count == 2
                    && value.links[0].text == "First link"
                    && value.links[0].href == "https://agent.test/#section"
                    && value.links[1].href == "https://example.com/two"
                    && !value.truncated
            )
        } else {
            check("page agent live: links list both anchors with absolute URLs", false)
        }
        let limited = awaitValue { try await control.links(limit: 1) }
        if case .success(let value) = limited {
            check(
                "page agent live: links respect the limit and mark truncation",
                value.links.count == 1 && value.truncated
            )
        } else {
            check("page agent live: links respect the limit and mark truncation", false)
        }

        let clicked = awaitValue { try await control.click(selector: "#btn") }
        let clickedState = awaitValue { () -> String in
            let value = try await evaluate(view, "return String(document.getElementById('out').textContent);", arguments: [:])
            return value as? String ?? ""
        }
        if case .success = clicked, case .success(let state) = clickedState {
            check(
                "page agent live: click by selector activates the control",
                state == "clicked"
            )
        } else {
            check("page agent live: click by selector activates the control", false)
        }

        let clickedText = awaitValue { try await control.click(text: "Press Me") }
        check("page agent live: click by text finds the control", isSuccess(clickedText))
        let clickedIndex = awaitValue { try await control.click(index: 1) }
        check("page agent live: click by index follows a link", isSuccess(clickedIndex))
        check(
            "page agent live: invalid selector is reported",
            isPageError(awaitValue { try await control.click(selector: "[") }, .invalidSelector)
        )
        check(
            "page agent live: missing selector is reported",
            isPageError(awaitValue { try await control.click(selector: "#missing") }, .elementNotFound)
        )

        let typed = awaitValue { try await control.type(selector: "#q", text: "new", clear: true) }
        let echo = awaitValue { () -> [String] in
            let value = try await evaluate(
                view,
                "return [String(document.getElementById('q').value), String(document.getElementById('echo').textContent)];",
                arguments: [:]
            )
            return value as? [String] ?? []
        }
        if case .success = typed, case .success(let values) = echo {
            check(
                "page agent live: type sets the value and fires input",
                values == ["new", "new"]
            )
        } else {
            check("page agent live: type sets the value and fires input", false)
        }
        let appended = awaitValue {
            try await control.type(selector: "#q", text: "!", clear: false)
        }
        let appendedValue = awaitValue { () -> String in
            let value = try await evaluate(view, "return String(document.getElementById('q').value);", arguments: [:])
            return value as? String ?? ""
        }
        if case .success = appended, case .success(let value) = appendedValue {
            check("page agent live: type appends when clear is false", value == "new!")
        } else {
            check("page agent live: type appends when clear is false", false)
        }

        let submitted = awaitValue {
            try await control.type(selector: "#q", text: "go", clear: true, submit: true)
        }
        let submittedState = awaitValue { () -> String in
            let value = try await evaluate(
                view,
                "return String(document.getElementById('submitted').textContent);",
                arguments: [:]
            )
            return value as? String ?? ""
        }
        if case .success(let outcome) = submitted, case .success(let state) = submittedState {
            check(
                "page agent live: submit requests the form submit",
                outcome.submitted && state == "yes"
            )
        } else {
            check("page agent live: submit requests the form submit", false)
        }
        check(
            "page agent live: typing a non-editable element is refused",
            isPageError(
                awaitValue { try await control.type(selector: "h1", text: "no") },
                .notEditable
            )
        )

        let editable = awaitValue {
            try await control.type(selector: "#edit", text: "changed", clear: true)
        }
        let editableText = awaitValue { () -> String in
            let value = try await evaluate(
                view,
                "return String(document.getElementById('edit').textContent);",
                arguments: [:]
            )
            return value as? String ?? ""
        }
        if case .success = editable, case .success(let value) = editableText {
            check("page agent live: type edits a contenteditable region", value == "changed")
        } else {
            check("page agent live: type edits a contenteditable region", false)
        }

        let handlers = awaitValue { () -> [String] in
            let value = try await evaluate(
                view,
                "return Object.keys((window.webkit && window.webkit.messageHandlers) || {});",
                arguments: [:]
            )
            return value as? [String] ?? []
        }
        if case .success(let names) = handlers {
            check("page agent live: scripts add no native message handlers", names.isEmpty)
        } else {
            check("page agent live: scripts add no native message handlers", false)
        }
    }

    private static func imageChecks(_ check: (String, Bool) -> Void) {
        let image = NSImage(size: NSSize(width: 200, height: 100))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        image.unlockFocus()
        let capture = BrowserPageAgentControl.BrowserPageImageEncoder.capture(
            image,
            maxEdge: 50,
            maximumBytes: 1_000_000
        )
        check(
            "page agent: capture downscales to the requested edge",
            capture?.width == 50 && capture?.height == 25
                && capture?.pngData.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true
        )
        check(
            "page agent: capture refuses an impossible byte budget",
            BrowserPageAgentControl.BrowserPageImageEncoder.capture(
                image,
                maxEdge: 50,
                maximumBytes: 1
            ) == nil
        )
    }

    // MARK: - Helpers

    private static func isSuccess<T>(_ result: Result<T, Error>?) -> Bool {
        if case .success = result { return true }
        return false
    }

    private static func isInvalidArgument<T>(_ result: Result<T, Error>?) -> Bool {
        guard case .failure(let error) = result,
              case BrowserPageAgentError.invalidArgument = error
        else { return false }
        return true
    }

    private static func isPageError<T>(_ result: Result<T, Error>?, _ expected: BrowserPageAgentError) -> Bool {
        guard case .failure(let error) = result else { return false }
        return (error as? BrowserPageAgentError) == expected
    }

    private static func awaitValue<T>(_ operation: @escaping @MainActor () async throws -> T) -> Result<T, Error>? {
        let box = PageCheckBox<T>()
        Task { @MainActor in
            do {
                box.value = .success(try await operation())
            } catch {
                box.value = .failure(error)
            }
        }
        let deadline = Date().addingTimeInterval(10)
        while box.value == nil, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return box.value
    }

    private static func evaluate(
        _ view: WKWebView,
        _ script: String,
        arguments: [String: Any]
    ) async throws -> Any? {
        let box: ScriptValue = try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript(
                script,
                arguments: arguments,
                in: nil,
                in: .defaultClient
            ) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: ScriptValue(value: value))
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
        return box.value
    }

    private static func wait(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return condition()
    }
}

private struct ScriptValue: @unchecked Sendable {
    let value: Any?
}

@MainActor
private final class PageCheckBox<T> {
    var value: Result<T, Error>?
}
