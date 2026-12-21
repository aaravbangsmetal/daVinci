import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Reads the frontmost app's focused window frame on a serial queue and
/// converts it to AppKit screen coordinates. It never reads window contents.
public final class AXWindowFrameSource: @unchecked Sendable {
    public static let shared = AXWindowFrameSource()
    private let queue = DispatchQueue(label: "davinci.marks.window-frame")

    public init() {}

    public func read(
        frontmostPID: pid_t?,
        primaryHeight: CGFloat,
        completion: @escaping @MainActor (CGRect?) -> Void
    ) {
        queue.async {
            let frame: CGRect?
            if let pid = frontmostPID {
                frame = Self.focusedWindowFrame(pid: pid, primaryHeight: primaryHeight)
            } else {
                frame = nil
            }
            DispatchQueue.main.async {
                completion(frame)
            }
        }
    }

    private static func focusedWindowFrame(pid: pid_t, primaryHeight: CGFloat) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, DesignTokens.AskCard.windowFrameTimeout)
        guard let windowValue = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(windowValue) == AXUIElementGetTypeID()
        else { return nil }
        let window = unsafeBitCast(windowValue, to: AXUIElement.self)
        guard let positionValue = attribute(window, kAXPositionAttribute),
              let sizeValue = attribute(window, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        let position = unsafeBitCast(positionValue, to: AXValue.self)
        let size = unsafeBitCast(sizeValue, to: AXValue.self)
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin),
              AXValueGetValue(size, .cgSize, &dimensions),
              dimensions.width > 0, dimensions.height > 0
        else { return nil }
        let y = primaryHeight - (origin.y + dimensions.height)
        return CGRect(x: origin.x, y: y, width: dimensions.width, height: dimensions.height)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }
}
