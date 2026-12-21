import ApplicationServices
import Foundation

/// One node in an Accessibility tree. Production nodes wrap `AXUIElement`;
/// tests substitute a plain tree so the traversal, filtering, row format and
/// actions run without an Accessibility grant.
public protocol MacAXNode: AnyObject {
    func axValue(_ attribute: String) -> Any?
    func axSet(_ attribute: String, _ value: Any) -> Bool
    func axPerform(_ action: String) -> Bool
    func axChildren() -> [MacAXNode]
    func axIsSame(_ other: MacAXNode) -> Bool
    var axIdentity: Int { get }
}

/// The application-level entry points the reader starts from.
public struct MacAXApplication: @unchecked Sendable {
    public let focusedWindow: @Sendable () -> MacAXNode?
    public let windows: @Sendable () -> [MacAXNode]
    public let menuBar: @Sendable () -> MacAXNode?

    public init(
        focusedWindow: @escaping @Sendable () -> MacAXNode?,
        windows: @escaping @Sendable () -> [MacAXNode],
        menuBar: @escaping @Sendable () -> MacAXNode?
    ) {
        self.focusedWindow = focusedWindow
        self.windows = windows
        self.menuBar = menuBar
    }
}

/// Reads typed values out of the untyped Core Foundation attributes.
public enum MacAXValue {
    public static func string(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    public static func bool(_ raw: Any?, default fallback: Bool) -> Bool {
        guard let raw else { return fallback }
        if let number = raw as? NSNumber { return number.boolValue }
        if let flag = raw as? Bool { return flag }
        if let text = raw as? String { return text == "1" || text.lowercased() == "true" }
        return fallback
    }

    public static func rect(_ raw: Any?) -> CGRect? {
        guard let raw else { return nil }
        let cf = raw as CFTypeRef
        guard CFGetTypeID(cf) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(cf, to: AXValue.self)
        var rect = CGRect.zero
        guard AXValueGetValue(value, .cgRect, &rect) else { return nil }
        return rect
    }

    public static func point(_ raw: Any?) -> CGPoint? {
        guard let raw else { return nil }
        let cf = raw as CFTypeRef
        guard CFGetTypeID(cf) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(cf, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    public static func size(_ raw: Any?) -> CGSize? {
        guard let raw else { return nil }
        let cf = raw as CFTypeRef
        guard CFGetTypeID(cf) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(cf, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    public static func elements(_ raw: Any?) -> [AXUIElement] {
        guard let raw else { return [] }
        let cf = raw as CFTypeRef
        let typeID = CFGetTypeID(cf)
        if typeID == CFArrayGetTypeID() {
            let array = unsafeBitCast(cf, to: CFArray.self)
            let count = CFArrayGetCount(array)
            var result: [AXUIElement] = []
            result.reserveCapacity(count)
            for index in 0..<count {
                guard let pointer = CFArrayGetValueAtIndex(array, index) else { continue }
                let element = unsafeBitCast(pointer, to: AXUIElement.self)
                if CFGetTypeID(element) == AXUIElementGetTypeID() {
                    result.append(element)
                }
            }
            return result
        }
        if typeID == AXUIElementGetTypeID() {
            return [unsafeBitCast(cf, to: AXUIElement.self)]
        }
        return []
    }
}

/// The production node over a real `AXUIElement`.
public final class SystemAXNode: MacAXNode, @unchecked Sendable {
    public let element: AXUIElement

    public init(_ element: AXUIElement) {
        self.element = element
    }

    public func axValue(_ attribute: String) -> Any? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value
    }

    public func axSet(_ attribute: String, _ value: Any) -> Bool {
        AXUIElementSetAttributeValue(element, attribute as CFString, value as AnyObject) == .success
    }

    public func axPerform(_ action: String) -> Bool {
        AXUIElementPerformAction(element, action as CFString) == .success
    }

    public func axChildren() -> [MacAXNode] {
        MacAXValue.elements(axValue(kAXChildrenAttribute)).map(SystemAXNode.init)
    }

    public func axIsSame(_ other: MacAXNode) -> Bool {
        guard let other = other as? SystemAXNode else { return false }
        return CFEqual(element, other.element)
    }

    public var axIdentity: Int {
        Int(truncatingIfNeeded: CFHash(element))
    }
}

/// The production application root over `AXUIElementCreateApplication(pid)`.
public enum SystemAXApplication {
    public static func make(pid: pid_t, timeout: Float = 0.25) -> MacAXApplication {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let root = SystemAXNode(app)
        return MacAXApplication(
            focusedWindow: {
                guard let raw = root.axValue(kAXFocusedWindowAttribute) else { return nil }
                let nodes = MacAXValue.elements(raw)
                return nodes.first.map(SystemAXNode.init)
            },
            windows: {
                MacAXValue.elements(root.axValue(kAXWindowsAttribute)).map(SystemAXNode.init)
            },
            menuBar: {
                guard let raw = root.axValue(kAXMenuBarAttribute) else { return nil }
                return MacAXValue.elements(raw).first.map(SystemAXNode.init)
            }
        )
    }
}

/// A backend supplies the application tree and the key-event fallback. The
/// production backend talks to Accessibility; tests substitute a fake.
public protocol MacAXBackend: Sendable {
    func application(pid: pid_t) -> MacAXApplication?
    func postText(_ text: String, to pid: pid_t) async -> Bool
}

public struct SystemAXBackend: MacAXBackend {
    public static let messagingTimeout: Float = 0.25

    public init() {}

    public func application(pid: pid_t) -> MacAXApplication? {
        guard pid > 0 else { return nil }
        return SystemAXApplication.make(pid: pid, timeout: Self.messagingTimeout)
    }

    public func postText(_ text: String, to pid: pid_t) async -> Bool {
        MacEventPoster.shared.typeText(text, to: pid)
    }
}
