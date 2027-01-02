import Foundation
import Workspace

enum BrowserPageHandlers {
    @MainActor
    static func register(into router: AgentRouter) {
        router.register(BrowserPageReadHandler())
        router.register(BrowserPageLinksHandler())
        router.register(BrowserPageClickHandler())
        router.register(BrowserPageTypeHandler())
        router.register(BrowserPageNavigateHandler())
        router.register(BrowserPageCaptureHandler())
    }
}

enum AgentBrowserPageLimits {
    static let defaultReadCharacters = 8_000
    static let maximumReadCharacters = 32_000
    static let defaultLinkLimit = 100
    static let maximumLinkLimit = 500
    static let defaultCaptureEdge = 1_024
    static let maximumCaptureEdge = 4_096
    static let maximumSelectorCharacters = 1_024
    static let maximumTextCharacters = 512
    static let maximumTypeCharacters = 32_000
    static let maximumURLLength = 8_192
    static let maximumCapturePNGBytes = 2 * 1_024 * 1_024
    static let maximumResponseBytes = AgentEndpointLimits.framePayloadBytes - 512
}

@MainActor
enum AgentBrowserPageAccess {
    static func object(_ params: JSONValue) throws -> [String: JSONValue] {
        guard let object = params.objectValue else {
            throw AgentError(code: "invalid_params", message: "params must be an object")
        }
        return object
    }

    static func pane(_ params: JSONValue) throws -> String {
        _ = try object(params)
        guard let text = params["pane"]?.stringValue, WorkspaceID(text) != nil else {
            throw AgentError(code: "invalid_params", message: "pane must be a 32-digit id")
        }
        return text
    }

    static func driver(for pane: String) throws -> any AgentBrowserPage {
        guard let page = AgentBrowserPages.shared.page(for: pane) else {
            throw AgentError(code: "not_found", message: "no browser page for pane")
        }
        return page
    }

    static func integer(
        _ raw: JSONValue?,
        name: String,
        range: ClosedRange<Int>
    ) throws -> Int? {
        guard let raw else { return nil }
        guard let number = raw.numberValue,
              number.isFinite,
              number == number.rounded(),
              number >= Double(range.lowerBound),
              number <= Double(range.upperBound)
        else {
            throw AgentError(
                code: "invalid_params",
                message: "\(name) must be a whole number from \(range.lowerBound) to \(range.upperBound)"
            )
        }
        return Int(number)
    }

    static func bool(_ raw: JSONValue?, name: String) throws -> Bool? {
        guard let raw else { return nil }
        guard let value = raw.boolValue else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a boolean")
        }
        return value
    }

    static func requiredString(
        _ raw: JSONValue?,
        name: String,
        maximum: Int
    ) throws -> String {
        guard let text = raw?.stringValue else {
            throw AgentError(code: "invalid_params", message: "\(name) must be a string")
        }
        guard !text.isEmpty, text.count <= maximum else {
            throw AgentError(
                code: "invalid_params",
                message: "\(name) must be 1 to \(maximum) characters"
            )
        }
        return text
    }

    static func requiredTrimmedString(
        _ raw: JSONValue?,
        name: String,
        maximum: Int
    ) throws -> String {
        let text = try requiredString(raw, name: name, maximum: maximum)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentError(code: "invalid_params", message: "\(name) must not be blank")
        }
        return trimmed
    }

    static func optionalString(
        _ raw: JSONValue?,
        name: String,
        maximum: Int
    ) throws -> String? {
        guard let raw else { return nil }
        let text = try requiredString(raw, name: name, maximum: maximum)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentError(code: "invalid_params", message: "\(name) must not be blank")
        }
        return trimmed
    }

    static func map(_ error: Error) -> AgentError {
        if let agentError = error as? AgentError { return agentError }
        guard let pageError = error as? AgentBrowserPageError else {
            return AgentError(code: "internal", message: "the browser page failed")
        }
        switch pageError {
        case .pageUnavailable:
            return AgentError(code: "not_found", message: "no browser page for pane")
        case .invalidArgument(let name):
            return AgentError(code: "invalid_params", message: "\(name) is invalid")
        case .invalidSelector:
            return AgentError(code: "invalid_params", message: "invalid selector")
        case .elementNotFound:
            return AgentError(code: "not_found", message: "no matching element on the page")
        case .notEditable:
            return AgentError(code: "invalid_params", message: "the element is not editable")
        case .scriptFailed:
            return AgentError(code: "internal", message: "the browser page could not run the script")
        case .captureFailed, .captureTooLarge:
            return AgentError(code: "internal", message: "the browser page could not be captured")
        case .navigationRejected:
            return AgentError(code: "invalid_params", message: "the URL is not allowed")
        }
    }
}

@MainActor
private struct BrowserPageReadHandler: AgentHandler {
    let method = "browser.page.read"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let raw = params["max_chars"]
        let maxCharacters = try AgentBrowserPageAccess.integer(
            raw,
            name: "max_chars",
            range: 1...AgentBrowserPageLimits.maximumReadCharacters
        ) ?? AgentBrowserPageLimits.defaultReadCharacters
        do {
            let reading = try await page.read(maxCharacters: maxCharacters)
            return .object([
                "url": .string(reading.url),
                "title": .string(reading.title),
                "text": .string(reading.text),
                "truncated": .bool(reading.truncated),
            ])
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}

@MainActor
private struct BrowserPageLinksHandler: AgentHandler {
    let method = "browser.page.links"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let raw = params["limit"]
        let limit = try AgentBrowserPageAccess.integer(
            raw,
            name: "limit",
            range: 1...AgentBrowserPageLimits.maximumLinkLimit
        ) ?? AgentBrowserPageLimits.defaultLinkLimit
        do {
            let result = try await page.links(limit: limit)
            return .object([
                "url": .string(result.url),
                "title": .string(result.title),
                "links": .array(result.links.map { link in
                    .object([
                        "index": .number(Double(link.index)),
                        "text": .string(link.text),
                        "href": .string(link.href),
                    ])
                }),
                "truncated": .bool(result.truncated),
            ])
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}

@MainActor
private struct BrowserPageClickHandler: AgentHandler {
    let method = "browser.page.click"
    let effect: AgentEffect = .input

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentBrowserPageAccess.object(params)
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let selector = try AgentBrowserPageAccess.optionalString(
            object["selector"],
            name: "selector",
            maximum: AgentBrowserPageLimits.maximumSelectorCharacters
        )
        let text = try AgentBrowserPageAccess.optionalString(
            object["text"],
            name: "text",
            maximum: AgentBrowserPageLimits.maximumTextCharacters
        )
        let index = try AgentBrowserPageAccess.integer(object["index"], name: "index", range: 1...10_000)
        let choices = [selector != nil, text != nil, index != nil].filter { $0 }.count
        guard choices == 1 else {
            throw AgentError(
                code: "invalid_params",
                message: "give exactly one of selector, text or index"
            )
        }
        do {
            let outcome: AgentBrowserPageOutcome
            if let selector {
                outcome = try await page.click(selector: selector)
            } else if let text {
                outcome = try await page.click(text: text)
            } else if let index {
                outcome = try await page.click(index: index)
            } else {
                throw AgentError(code: "invalid_params", message: "missing click target")
            }
            var result: [String: JSONValue] = [
                "clicked": .bool(true),
                "url": .string(outcome.url),
                "title": .string(outcome.title),
            ]
            if let tag = outcome.tag { result["tag"] = .string(tag) }
            return .object(result)
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}

@MainActor
private struct BrowserPageTypeHandler: AgentHandler {
    let method = "browser.page.type"
    let effect: AgentEffect = .input

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let selector = try AgentBrowserPageAccess.requiredTrimmedString(
            params["selector"],
            name: "selector",
            maximum: AgentBrowserPageLimits.maximumSelectorCharacters
        )
        guard let text = params["text"]?.stringValue else {
            throw AgentError(code: "invalid_params", message: "text must be a string")
        }
        guard text.count <= AgentBrowserPageLimits.maximumTypeCharacters else {
            throw AgentError(
                code: "invalid_params",
                message: "text must be at most \(AgentBrowserPageLimits.maximumTypeCharacters) characters"
            )
        }
        let submit = try AgentBrowserPageAccess.bool(params["submit"], name: "submit") ?? false
        let clear = try AgentBrowserPageAccess.bool(params["clear"], name: "clear") ?? true
        do {
            let outcome = try await page.type(
                selector: selector,
                text: text,
                clear: clear,
                submit: submit
            )
            var result: [String: JSONValue] = [
                "typed": .bool(true),
                "submitted": .bool(outcome.submitted),
                "url": .string(outcome.url),
                "title": .string(outcome.title),
            ]
            if let tag = outcome.tag { result["tag"] = .string(tag) }
            return .object(result)
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}

@MainActor
private struct BrowserPageNavigateHandler: AgentHandler {
    let method = "browser.page.navigate"
    let effect: AgentEffect = .input

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let raw = try AgentBrowserPageAccess.requiredString(
            params["url"],
            name: "url",
            maximum: AgentBrowserPageLimits.maximumURLLength
        )
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\0"), let url = URL(string: text) else {
            throw AgentError(code: "invalid_params", message: "url must be a valid http, https or about URL")
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let allowed = scheme == "about" || ((scheme == "http" || scheme == "https") && url.host != nil)
        guard allowed else {
            throw AgentError(code: "invalid_params", message: "url must be a valid http, https or about URL")
        }
        do {
            let outcome = try await page.navigate(to: url)
            var result: [String: JSONValue] = [
                "navigated": .bool(true),
                "url": .string(outcome.url),
                "title": .string(outcome.title),
            ]
            if let tag = outcome.tag { result["tag"] = .string(tag) }
            return .object(result)
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}

@MainActor
private struct BrowserPageCaptureHandler: AgentHandler {
    let method = "browser.page.capture"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let pane = try AgentBrowserPageAccess.pane(params)
        let page = try AgentBrowserPageAccess.driver(for: pane)
        let maxEdge = try AgentBrowserPageAccess.integer(
            params["max_edge"],
            name: "max_edge",
            range: 1...AgentBrowserPageLimits.maximumCaptureEdge
        ) ?? AgentBrowserPageLimits.defaultCaptureEdge
        do {
            let capture = try await page.capture(maxEdge: maxEdge)
            guard !capture.pngData.isEmpty,
                  capture.pngData.count <= AgentBrowserPageLimits.maximumCapturePNGBytes,
                  capture.width > 0,
                  capture.height > 0
            else {
                throw AgentError(code: "internal", message: "the browser page could not be captured")
            }
            let result: JSONValue = .object([
                "png_base64": .string(capture.pngData.base64EncodedString()),
                "width": .number(Double(capture.width)),
                "height": .number(Double(capture.height)),
            ])
            guard AgentJSON.encode(result).count <= AgentBrowserPageLimits.maximumResponseBytes else {
                throw AgentError(code: "internal", message: "the browser page capture is too large")
            }
            return result
        } catch {
            throw AgentBrowserPageAccess.map(error)
        }
    }
}
