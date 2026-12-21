import ApplicationServices
import CoreGraphics
import Foundation

/// The result of one Accessibility action on an element.
public struct MacActionResult: Equatable, Sendable {
    public let ok: Bool
    public let code: String?
    public let message: String

    public init(ok: Bool, code: String? = nil, message: String = "") {
        self.ok = ok
        self.code = code
        self.message = message
    }

    public static let ok = MacActionResult(ok: true)
    public static let staleTarget = MacActionResult(
        ok: false,
        code: "stale_target",
        message: "The element moved or changed since the table was read."
    )
    public static let notFound = MacActionResult(
        ok: false,
        code: "not_found",
        message: "No element with that number is in the table."
    )
    public static let unsupported = MacActionResult(
        ok: false,
        code: "unsupported",
        message: "The element does not support that action."
    )

    public static func failed(_ message: String, code: String = "failed") -> MacActionResult {
        MacActionResult(ok: false, code: code, message: message)
    }
}

/// Reads the target app's element table and acts on its elements. Every read
/// and action runs on one serial queue, off the main thread, so a slow target
/// app never stalls the UI.
public final class MacElementTableService: @unchecked Sendable {
    public static let shared = MacElementTableService()

    /// How long a typed value may take to appear before key events take over.
    public static let valueVerifyTimeout: TimeInterval = 0.3
    public static let valueVerifyInterval: TimeInterval = 0.025
    /// Frames are compared at half a point so sub-pixel window rounding does
    /// not read as movement.
    public static let frameTolerance: CGFloat = 0.5

    private let queue = DispatchQueue(label: "davinci.mac.elements")
    private let backend: any MacAXBackend
    private var snapshots: [pid_t: [MacElement]] = [:]

    public init(backend: any MacAXBackend = SystemAXBackend()) {
        self.backend = backend
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: - Reading

    public func snapshotElements(pid: pid_t) async throws -> [MacElement] {
        let backend = self.backend
        return await run {
            guard let application = backend.application(pid: pid) else {
                self.snapshots[pid] = []
                return []
            }
            let elements = MacElementReader.elements(in: application)
            self.snapshots[pid] = elements
            return elements
        }
    }

    public func snapshot(pid: pid_t, mapping: MacFrameMapping) async -> (elements: [MacElement], rows: [String]) {
        let elements = (try? await snapshotElements(pid: pid)) ?? []
        return (elements, MacElementRow.lines(for: elements, mapping: mapping))
    }

    /// The rows of the last snapshot taken for `pid`, in frame pixels.
    public func rows(pid: pid_t, mapping: MacFrameMapping) async -> [String] {
        await run {
            MacElementRow.lines(for: self.snapshots[pid] ?? [], mapping: mapping)
        }
    }

    public func cachedSnapshot(pid: pid_t) async -> [MacElement] {
        await run { self.snapshots[pid] ?? [] }
    }

    // MARK: - Acting

    public func press(number: Int, pid: pid_t) async -> MacActionResult {
        let backend = self.backend
        return await run {
            switch self.prepare(number: number, pid: pid, backend: backend) {
            case .failure(let result):
                return result
            case .success(let binding):
                guard binding.node.axPerform(kAXPressAction) else { return .unsupported }
                return .ok
            }
        }
    }

    public func focus(number: Int, pid: pid_t) async -> MacActionResult {
        let backend = self.backend
        return await run {
            switch self.prepare(number: number, pid: pid, backend: backend) {
            case .failure(let result):
                return result
            case .success(let binding):
                guard binding.node.axSet(kAXFocusedAttribute, true) else { return .unsupported }
                return .ok
            }
        }
    }

    public func type(number: Int, text: String, pid: pid_t) async -> MacActionResult {
        let backend = self.backend
        let prepared: MacActionResult? = await run {
            switch self.prepare(number: number, pid: pid, backend: backend) {
            case .failure(let result):
                return result
            case .success(let binding):
                guard binding.node.axSet(kAXFocusedAttribute, true) else {
                    return .unsupported
                }
                let oldValue = MacAXValue.string(binding.node.axValue(kAXValueAttribute))
                // AXSelectedText replaces the selection; AXValue replaces the
                // whole field. Try the least destructive one first.
                _ = binding.node.axSet(kAXSelectedTextAttribute, text)
                var value = MacAXValue.string(binding.node.axValue(kAXValueAttribute))
                if !Self.valueMatches(value, expected: text, oldValue: oldValue) {
                    _ = binding.node.axSet(kAXValueAttribute, text)
                    value = MacAXValue.string(binding.node.axValue(kAXValueAttribute))
                }
                if Self.valueMatches(value, expected: text, oldValue: oldValue) {
                    return .ok
                }
                let deadline = ProcessInfo.processInfo.systemUptime + Self.valueVerifyTimeout
                while ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: Self.valueVerifyInterval)
                    value = MacAXValue.string(binding.node.axValue(kAXValueAttribute))
                    if Self.valueMatches(value, expected: text, oldValue: oldValue) {
                        return .ok
                    }
                }
                return nil
            }
        }
        if let prepared {
            return prepared
        }
        // The value did not change: fall back to app-targeted key events.
        guard await backend.postText(text, to: pid) else {
            return .failed("The field did not take the value and key events could not be posted.")
        }
        return MacActionResult(ok: true, code: "key_events", message: "Typed with background key events.")
    }

    private static func valueMatches(_ value: String?, expected: String, oldValue: String?) -> Bool {
        guard let value else { return false }
        if value == expected { return true }
        if let oldValue, value == oldValue { return false }
        return value.contains(expected)
    }

    private enum Preparation {
        case success(MacElementBinding)
        case failure(MacActionResult)
    }

    /// Re-reads the table, stores it as the current snapshot and checks the
    /// element still has the role, name and frame the model was shown.
    private func prepare(number: Int, pid: pid_t, backend: any MacAXBackend) -> Preparation {
        guard let application = backend.application(pid: pid) else {
            return .failure(.notFound)
        }
        let bindings = MacElementReader.bindings(in: application)
        let elements = bindings.map(\.element)
        let previous = snapshots[pid]
        snapshots[pid] = elements
        guard number >= 1, let binding = bindings.first(where: { $0.element.number == number }) else {
            return .failure(.notFound)
        }
        if let previous {
            guard let old = previous.first(where: { $0.number == number }),
                  Self.sameTarget(old, binding.element) else {
                return .failure(.staleTarget)
            }
        }
        return .success(binding)
    }

    public static func sameTarget(_ old: MacElement, _ new: MacElement) -> Bool {
        guard old.axRole == new.axRole, old.name == new.name else { return false }
        return abs(old.frame.minX - new.frame.minX) <= frameTolerance
            && abs(old.frame.minY - new.frame.minY) <= frameTolerance
            && abs(old.frame.width - new.frame.width) <= frameTolerance
            && abs(old.frame.height - new.frame.height) <= frameTolerance
    }
}

extension MacElementTableService: ElementTable {
    public func snapshot(pid: pid_t) async throws -> [Element] {
        let elements = try await snapshotElements(pid: pid)
        return elements.map { element in
            Element(
                index: element.number,
                role: element.role,
                name: element.name,
                value: element.value,
                frame: element.frame,
                actions: element.actions,
                isSecure: false
            )
        }
    }
}
