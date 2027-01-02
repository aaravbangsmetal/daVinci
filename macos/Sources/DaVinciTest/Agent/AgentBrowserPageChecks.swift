import AppKit
@testable import DaVinciKit
import Foundation
@testable import Workspace

/// P30.4 app endpoint checks for browser page control. The page driver is a
/// fake so the handlers, limits, consent gate and registry are checked
/// without a live WebKit process; BrowserPane checks run the real engine.
@MainActor
enum AgentBrowserPageChecks {
    static func run(_ check: (String, Bool) -> Void) {
        routerChecks(check)
        readChecks(check)
        linksChecks(check)
        clickChecks(check)
        typeChecks(check)
        navigateChecks(check)
        captureChecks(check)
        errorChecks(check)
        registryChecks(check)
        consentChecks(check)
    }

    private static let pane = "22222222222222222222222222222222"

    private static func handle(
        _ method: String,
        _ params: JSONValue,
        _ context: AgentCallContext = AgentCallContext(clientKind: "test")
    ) -> Result<JSONValue, AgentError>? {
        runMainTask {
            await AgentRouter.shared.handle(method: method, params: params, context: context)
        }
    }

    private static func errorCode(_ result: Result<JSONValue, AgentError>?) -> String? {
        guard case .failure(let error)? = result else { return nil }
        return error.code
    }

    private static func routerChecks(_ check: (String, Bool) -> Void) {
        let methods = [
            "browser.page.read", "browser.page.links", "browser.page.click",
            "browser.page.type", "browser.page.navigate", "browser.page.capture",
        ]
        check(
            "browser page: all six page methods are registered",
            methods.allSatisfy { AgentRouter.shared.handles($0) }
        )
    }

    private static func readChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        fake.reading = AgentBrowserPageReading(
            url: "https://example.com/a",
            title: "Example",
            text: "hello page",
            truncated: false
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        if case .success(let value)? = handle(
            "browser.page.read",
            .object(["pane": .string(pane), "max_chars": .number(200)])
        ) {
            check(
                "browser page: read returns url, title, text and truncated",
                value["url"]?.stringValue == "https://example.com/a"
                    && value["title"]?.stringValue == "Example"
                    && value["text"]?.stringValue == "hello page"
                    && value["truncated"]?.boolValue == false
                    && fake.lastReadCharacters == 200
            )
        } else {
            check("browser page: read returns url, title, text and truncated", false)
        }

        let calls = fake.calls.count
        if case .success? = handle("browser.page.read", .object(["pane": .string(pane)])),
           fake.lastReadCharacters == 8_000
        {
            check("browser page: read defaults to 8000 characters", true)
        } else {
            check("browser page: read defaults to 8000 characters", false)
        }
        let rejected = [
            JSONValue.object(["pane": .string(pane), "max_chars": .number(0)]),
            .object(["pane": .string(pane), "max_chars": .number(32_001)]),
            .object(["pane": .string(pane), "max_chars": .number(1.5)]),
            .object(["pane": .string(pane), "max_chars": .string("10")]),
        ]
        check(
            "browser page: read rejects out-of-range and non-integer limits",
            rejected.allSatisfy {
                errorCode(handle("browser.page.read", $0)) == "invalid_params"
            } && fake.calls.count == calls + 1
        )
    }

    private static func linksChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        fake.linksResult = AgentBrowserPageLinks(
            url: "https://example.com/a",
            title: "Example",
            links: [
                AgentBrowserPageLink(index: 1, text: "Docs", href: "https://example.com/docs"),
                AgentBrowserPageLink(index: 2, text: "News", href: "https://example.com/news"),
            ],
            truncated: true
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        if case .success(let value)? = handle(
            "browser.page.links",
            .object(["pane": .string(pane), "limit": .number(2)])
        ) {
            let links = value["links"]?.arrayValue ?? []
            check(
                "browser page: links returns indexed link text and absolute URLs",
                links.count == 2
                    && links[0]["index"]?.numberValue == 1
                    && links[0]["text"]?.stringValue == "Docs"
                    && links[0]["href"]?.stringValue == "https://example.com/docs"
                    && links[1]["index"]?.numberValue == 2
                    && value["truncated"]?.boolValue == true
                    && fake.lastLinksLimit == 2
            )
        } else {
            check("browser page: links returns indexed link text and absolute URLs", false)
        }
        if case .success? = handle("browser.page.links", .object(["pane": .string(pane)])) {
            check("browser page: links defaults to 100 links", fake.lastLinksLimit == 100)
        } else {
            check("browser page: links defaults to 100 links", false)
        }
        let rejected = [
            JSONValue.object(["pane": .string(pane), "limit": .number(0)]),
            .object(["pane": .string(pane), "limit": .number(501)]),
            .object(["pane": .string(pane), "limit": .number(2.5)]),
        ]
        check(
            "browser page: links rejects invalid limits",
            rejected.allSatisfy {
                errorCode(handle("browser.page.links", $0)) == "invalid_params"
            }
        )
    }

    private static func clickChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        fake.outcome = AgentBrowserPageOutcome(
            url: "https://example.com/a",
            title: "Example",
            tag: "button",
            submitted: false
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        if case .success(let value)? = handle(
            "browser.page.click",
            .object(["pane": .string(pane), "selector": .string(" #go ")])
        ) {
            check(
                "browser page: click by selector returns the click result and tag",
                value["clicked"]?.boolValue == true
                    && value["url"]?.stringValue == "https://example.com/a"
                    && value["title"]?.stringValue == "Example"
                    && value["tag"]?.stringValue == "button"
                    && fake.calls.last == "clickSelector:#go"
            )
        } else {
            check("browser page: click by selector returns the click result and tag", false)
        }
        if case .success? = handle(
            "browser.page.click",
            .object(["pane": .string(pane), "text": .string(" Next ")])
        ) {
            check(
                "browser page: click by text trims the label",
                fake.calls.last == "clickText:Next"
            )
        } else {
            check("browser page: click by text trims the label", false)
        }
        if case .success? = handle(
            "browser.page.click",
            .object(["pane": .string(pane), "index": .number(2)])
        ) {
            check(
                "browser page: click by index uses a one-based link index",
                fake.calls.last == "clickIndex:2"
            )
        } else {
            check("browser page: click by index uses a one-based link index", false)
        }

        let calls = fake.calls.count
        let rejected = [
            JSONValue.object(["pane": .string(pane)]),
            .object([
                "pane": .string(pane), "selector": .string("#a"), "text": .string("A"),
            ]),
            .object(["pane": .string(pane), "selector": .string("  ")]),
            .object(["pane": .string(pane), "text": .string("")]),
            .object(["pane": .string(pane), "index": .number(0)]),
            .object(["pane": .string(pane), "index": .number(1.5)]),
            .object(["pane": .string(pane), "selector": .number(1)]),
        ]
        check(
            "browser page: click needs exactly one valid selector, text or index",
            rejected.allSatisfy {
                errorCode(handle("browser.page.click", $0)) == "invalid_params"
            } && fake.calls.count == calls
        )
    }

    private static func typeChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        fake.outcome = AgentBrowserPageOutcome(
            url: "https://example.com/a",
            title: "Example",
            tag: "input",
            submitted: true
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        if case .success(let value)? = handle(
            "browser.page.type",
            .object([
                "pane": .string(pane),
                "selector": .string(" #q "),
                "text": .string("hello"),
            ])
        ) {
            check(
                "browser page: type defaults to replace and no submit",
                value["typed"]?.boolValue == true
                    && value["submitted"]?.boolValue == true
                    && value["tag"]?.stringValue == "input"
                    && fake.lastType?.selector == "#q"
                    && fake.lastType?.text == "hello"
                    && fake.lastType?.clear == true
                    && fake.lastType?.submit == false
            )
        } else {
            check("browser page: type defaults to replace and no submit", false)
        }
        _ = handle(
            "browser.page.type",
            .object([
                "pane": .string(pane),
                "selector": .string("#q"),
                "text": .string("!"),
                "clear": .bool(false),
                "submit": .bool(true),
            ])
        )
        check(
            "browser page: type passes append and submit flags",
            fake.lastType?.clear == false && fake.lastType?.submit == true
        )

        let calls = fake.calls.count
        let rejected = [
            JSONValue.object(["pane": .string(pane), "text": .string("x")]),
            .object(["pane": .string(pane), "selector": .string("#q")]),
            .object(["pane": .string(pane), "selector": .string("#q"), "text": .string("x"), "clear": .string("yes")]),
            .object(["pane": .string(pane), "selector": .string("#q"), "text": .string("x"), "submit": .number(1)]),
            .object(["pane": .string(pane), "selector": .string(" "), "text": .string("x")]),
            .object([
                "pane": .string(pane), "selector": .string("#q"),
                "text": .string(String(repeating: "a", count: 32_001)),
            ]),
        ]
        check(
            "browser page: type rejects missing fields and non-boolean flags",
            rejected.allSatisfy {
                errorCode(handle("browser.page.type", $0)) == "invalid_params"
            } && fake.calls.count == calls
        )
    }

    private static func navigateChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        let allowed = [
            "https://example.com/a",
            "http://localhost:3000/",
            "about:blank",
        ]
        var allAllowed = true
        for text in allowed {
            guard case .success(let value)? = handle(
                "browser.page.navigate",
                .object(["pane": .string(pane), "url": .string(text)])
            ), value["navigated"]?.boolValue == true,
               fake.lastNavigated?.absoluteString == URL(string: text)?.absoluteString
            else {
                allAllowed = false
                continue
            }
        }
        check("browser page: navigate allows http, https and about URLs", allAllowed)

        let calls = fake.calls.count
        let rejected = [
            "",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,hello",
            "mailto:dev@example.com",
            "ssh://example.com/",
            "https://",
            "https://exa mple.com/",
            "example.com",
        ]
        check(
            "browser page: navigate rejects non-web schemes and malformed URLs",
            rejected.allSatisfy {
                errorCode(handle(
                    "browser.page.navigate",
                    .object(["pane": .string(pane), "url": .string($0)])
                )) == "invalid_params"
            } && fake.calls.count == calls
        )
    }

    private static func captureChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        fake.captureResult = AgentBrowserPageCapture(
            pngData: Data([0x89, 0x50, 0x4E, 0x47]),
            width: 320,
            height: 200
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        if case .success(let value)? = handle(
            "browser.page.capture",
            .object(["pane": .string(pane)])
        ) {
            check(
                "browser page: capture defaults to a 1024 edge and returns base64 PNG",
                value["png_base64"]?.stringValue == Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
                    && value["width"]?.numberValue == 320
                    && value["height"]?.numberValue == 200
                    && fake.lastCaptureEdge == 1_024
            )
        } else {
            check("browser page: capture defaults to a 1024 edge and returns base64 PNG", false)
        }
        if case .success? = handle(
            "browser.page.capture",
            .object(["pane": .string(pane), "max_edge": .number(4_096)])
        ) {
            check("browser page: capture passes max_edge", fake.lastCaptureEdge == 4_096)
        } else {
            check("browser page: capture passes max_edge", false)
        }

        fake.captureResult = AgentBrowserPageCapture(
            pngData: Data(count: 200_000),
            width: 100,
            height: 100
        )
        check(
            "browser page: capture refuses a response over the frame budget",
            errorCode(handle("browser.page.capture", .object(["pane": .string(pane)]))) == "internal"
        )
        fake.captureResult = AgentBrowserPageCapture(
            pngData: Data(count: 2 * 1_024 * 1_024 + 1),
            width: 100,
            height: 100
        )
        check(
            "browser page: capture refuses an oversized PNG",
            errorCode(handle("browser.page.capture", .object(["pane": .string(pane)]))) == "internal"
        )
        let calls = fake.calls.count
        let rejected = [
            JSONValue.object(["pane": .string(pane), "max_edge": .number(0)]),
            .object(["pane": .string(pane), "max_edge": .number(4_097)]),
            .object(["pane": .string(pane), "max_edge": .number(10.5)]),
        ]
        check(
            "browser page: capture rejects invalid edges",
            rejected.allSatisfy {
                errorCode(handle("browser.page.capture", $0)) == "invalid_params"
            } && fake.calls.count == calls
        )
    }

    private static func errorChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        AgentBrowserPages.shared.register(fake, forPane: pane)
        defer { AgentBrowserPages.shared.reset() }

        let cases: [(AgentBrowserPageError, String)] = [
            (.pageUnavailable, "not_found"),
            (.invalidArgument("maxCharacters"), "invalid_params"),
            (.invalidSelector, "invalid_params"),
            (.elementNotFound, "not_found"),
            (.notEditable, "invalid_params"),
            (.scriptFailed, "internal"),
            (.captureFailed, "internal"),
            (.captureTooLarge, "internal"),
            (.navigationRejected, "invalid_params"),
        ]
        check(
            "browser page: driver errors map to protocol codes",
            cases.allSatisfy { error, code in
                fake.error = error
                return errorCode(handle("browser.page.read", .object(["pane": .string(pane)]))) == code
            }
        )
        fake.error = nil

        check(
            "browser page: an unregistered pane answers not_found",
            errorCode(handle(
                "browser.page.read",
                .object(["pane": .string("33333333333333333333333333333333")])
            )) == "not_found"
        )
        let badPanes: [JSONValue] = [
            .object([:]),
            .object(["pane": .string("short")]),
            .object(["pane": .number(1)]),
            .array([]),
        ]
        check(
            "browser page: missing or malformed pane ids answer invalid_params",
            badPanes.allSatisfy {
                errorCode(handle("browser.page.read", $0)) == "invalid_params"
            }
        )
    }

    private static func registryChecks(_ check: (String, Bool) -> Void) {
        let fake = FakeAgentBrowserPage()
        AgentBrowserPages.shared.reset()
        check("browser page: registry starts empty", AgentBrowserPages.shared.count == 0)
        AgentBrowserPages.shared.register(fake, forPane: pane)
        check(
            "browser page: registry returns the page for its pane",
            AgentBrowserPages.shared.count == 1
                && AgentBrowserPages.shared.page(for: pane) === fake
                && AgentBrowserPages.shared.page(for: "33333333333333333333333333333333") == nil
        )
        AgentBrowserPages.shared.unregister(pane: pane)
        check(
            "browser page: unregistering removes the page",
            AgentBrowserPages.shared.count == 0 && AgentBrowserPages.shared.page(for: pane) == nil
        )
        AgentBrowserPages.shared.register(fake, forPane: pane)
        AgentBrowserPages.shared.reset()
        check("browser page: reset clears registered pages", AgentBrowserPages.shared.count == 0)
    }

    private static func consentChecks(_ check: (String, Bool) -> Void) {
        let context = AgentCallContext(clientKind: "mcp", agentName: "browser-agent")
        let paneParams = JSONValue.object(["pane": .string(pane)])
        let shortPane = String(pane.prefix(8))
        AgentConsentGate.shared.reset()
        var prompts: [String] = []
        var answer = false
        AgentConsentGate.shared.answerPrompt = { prompt in
            prompts.append(prompt.message)
            return answer
        }
        defer {
            AgentConsentGate.shared.answerPrompt = nil
            AgentConsentGate.shared.reset()
        }

        func refusal(_ method: String, _ params: JSONValue = paneParams) -> AgentError?? {
            runMainTask {
                await AgentConsentGate.shared.refusal(method: method, params: params, context: context)
            }
        }

        answer = false
        let contentMethods = [
            "browser.page.read", "browser.page.links", "browser.page.capture",
        ]
        let contentDenied = contentMethods.allSatisfy { method in
            guard case .some(.some(let error)) = refusal(method) else { return false }
            return error.code == "denied" && error.message == "needs_grant"
        }
        check(
            "browser page consent: reading, listing links and capture ask before sending page content",
            contentDenied && prompts.count == contentMethods.count
                && prompts.allSatisfy { $0.contains("read") && $0.contains(shortPane) }
        )

        let inputMethods = [
            "browser.page.click", "browser.page.type", "browser.page.navigate",
        ]
        prompts.removeAll()
        let inputDenied = inputMethods.allSatisfy { method in
            guard case .some(.some(let error)) = refusal(method) else { return false }
            return error.code == "denied" && error.message == "needs_grant"
        }
        check(
            "browser page consent: click, type and navigate need an input grant",
            inputDenied && prompts.count == inputMethods.count
                && prompts[0].contains("click in") && prompts[0].contains(shortPane)
                && prompts[1].contains("type in") && prompts[1].contains(shortPane)
                && prompts[2].contains("navigate") && prompts[2].contains(shortPane)
        )

        answer = true
        prompts.removeAll()
        guard case .some(.none) = refusal("browser.page.click") else {
            check("browser page consent: Allow grants input for the pane", false)
            return
        }
        let repeated = refusal("browser.page.click")
        answer = false
        let contentStillNeedsGrant: Bool
        if case .some(.some(let error)) = refusal("browser.page.read") {
            contentStillNeedsGrant = error.code == "denied" && error.message == "needs_grant"
        } else {
            contentStillNeedsGrant = false
        }
        check(
            "browser page consent: an input grant is reused and does not grant page reads",
            prompts.count == 2 && repeated == .some(.none) && contentStillNeedsGrant
        )

        answer = true
        prompts.removeAll()
        guard case .some(.none) = refusal("browser.page.read") else {
            check("browser page consent: Allow grants reading the pane once", false)
            return
        }
        check(
            "browser page consent: a content grant is reused for links and capture",
            refusal("browser.page.links") == .some(.none)
                && refusal("browser.page.capture") == .some(.none)
                && prompts.count == 1
        )

        let ownContext = AgentCallContext(clientKind: "mcp", agentName: "browser-agent", pane: pane)
        let own = runMainTask {
            await AgentConsentGate.shared.refusal(
                method: "browser.page.type",
                params: paneParams,
                context: ownContext
            )
        }
        check(
            "browser page consent: an agent's own pane needs no prompt",
            own == .some(.none) && prompts.count == 1
        )
        let missingPane = refusal("browser.page.read", .object([:]))
        check(
            "browser page consent: a missing pane id is left to the handler",
            missingPane == .some(.none) && prompts.count == 1
        )
    }
}

@MainActor
private final class FakeAgentBrowserPage: AgentBrowserPage {
    struct TypeCall: Equatable {
        let selector: String
        let text: String
        let clear: Bool
        let submit: Bool
    }

    var reading = AgentBrowserPageReading(url: "", title: "", text: "", truncated: false)
    var linksResult = AgentBrowserPageLinks(url: "", title: "", links: [], truncated: false)
    var outcome = AgentBrowserPageOutcome(url: "", title: "")
    var captureResult = AgentBrowserPageCapture(pngData: Data(), width: 0, height: 0)
    var error: AgentBrowserPageError?

    var calls: [String] = []
    var lastReadCharacters: Int?
    var lastLinksLimit: Int?
    var lastType: TypeCall?
    var lastNavigated: URL?
    var lastCaptureEdge: Int?

    private func record(_ call: String) throws {
        calls.append(call)
        if let error { throw error }
    }

    func read(maxCharacters: Int) async throws -> AgentBrowserPageReading {
        lastReadCharacters = maxCharacters
        try record("read")
        return reading
    }

    func links(limit: Int) async throws -> AgentBrowserPageLinks {
        lastLinksLimit = limit
        try record("links")
        return linksResult
    }

    func click(selector: String) async throws -> AgentBrowserPageOutcome {
        try record("clickSelector:\(selector)")
        return outcome
    }

    func click(text: String) async throws -> AgentBrowserPageOutcome {
        try record("clickText:\(text)")
        return outcome
    }

    func click(index: Int) async throws -> AgentBrowserPageOutcome {
        try record("clickIndex:\(index)")
        return outcome
    }

    func type(
        selector: String,
        text: String,
        clear: Bool,
        submit: Bool
    ) async throws -> AgentBrowserPageOutcome {
        lastType = TypeCall(selector: selector, text: text, clear: clear, submit: submit)
        try record("type:\(selector)")
        return outcome
    }

    func navigate(to url: URL) async throws -> AgentBrowserPageOutcome {
        lastNavigated = url
        try record("navigate:\(url.absoluteString)")
        return outcome
    }

    func capture(maxEdge: Int) async throws -> AgentBrowserPageCapture {
        lastCaptureEdge = maxEdge
        try record("capture")
        return captureResult
    }
}
