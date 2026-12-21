import CoreGraphics
import Foundation
import os

public enum MacEventMode: String, Equatable, Sendable {
    /// Keys and clicks posted to the target process only; the person's
    /// pointer and frontmost app do not move.
    case background
    /// Real pointer and keyboard events posted at the HID tap, behind the
    /// person's Drive opt-in.
    case drive
}

public enum MacMouseButton: String, Equatable, Sendable, CaseIterable {
    case left
    case right
    case center

    public var cgButton: CGMouseButton {
        switch self {
        case .left: .left
        case .right: .right
        case .center: .center
        }
    }

    public var downType: CGEventType {
        switch self {
        case .left: .leftMouseDown
        case .right: .rightMouseDown
        case .center: .otherMouseDown
        }
    }

    public var upType: CGEventType {
        switch self {
        case .left: .leftMouseUp
        case .right: .rightMouseUp
        case .center: .otherMouseUp
        }
    }

    public var draggedType: CGEventType {
        switch self {
        case .left: .leftMouseDragged
        case .right: .rightMouseDragged
        case .center: .otherMouseDragged
        }
    }
}

/// Where posted events go. Production posts to the process or the HID tap;
/// tests record the events instead.
public protocol MacEventSink: AnyObject, Sendable {
    func post(_ event: CGEvent, to pid: pid_t?)
}

public final class SystemMacEventSink: MacEventSink, @unchecked Sendable {
    public init() {}

    public func post(_ event: CGEvent, to pid: pid_t?) {
        if let pid {
            event.postToPid(pid)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }
}

/// Builds and posts keyboard and mouse events, tracks everything it holds
/// down and lifts it all on `releaseAll()`.
public final class MacEventPoster: @unchecked Sendable {
    public static let shared = MacEventPoster()

    private struct HeldKey: Sendable {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let pid: pid_t?
    }

    private struct HeldMouse: Sendable {
        let button: MacMouseButton
        let pid: pid_t?
        var lastPoint: CGPoint
    }

    private struct State {
        var heldKeys: [HeldKey] = []
        var heldMouse: [HeldMouse] = []
    }

    private let sink: any MacEventSink
    private let layoutProvider: @Sendable () -> MacKeyboardLayout?
    private let source = CGEventSource(stateID: .privateState)
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(
        sink: any MacEventSink = SystemMacEventSink(),
        layout: @escaping @Sendable () -> MacKeyboardLayout? = { MacKeyboardLayout.current() }
    ) {
        self.sink = sink
        self.layoutProvider = layout
    }

    // MARK: - Text and keys

    public func typeText(_ text: String, to pid: pid_t) -> Bool {
        typeText(text, mode: .background, pid: pid)
    }

    /// Posts text as unicode key events in chunks of at most 20 UTF-16 units.
    @discardableResult
    public func typeText(_ text: String, mode: MacEventMode, pid: pid_t?) -> Bool {
        guard !text.isEmpty else { return true }
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        for chunk in MacUnicodeChunker.chunks(text) {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return false
            }
            chunk.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
            }
            down.flags = []
            up.flags = []
            MacEventMarker.apply(to: down)
            MacEventMarker.apply(to: up)
            sink.post(down, to: destination)
            sink.post(up, to: destination)
        }
        return true
    }

    @discardableResult
    public func postChord(_ text: String, mode: MacEventMode, pid: pid_t?) -> Bool {
        guard let chord = MacKeyChord.parse(text),
              let stroke = MacChordResolver.resolve(chord, layout: layoutProvider()) else {
            return false
        }
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let down = keyEvent(stroke, down: true),
              let up = keyEvent(stroke, down: false) else { return false }
        sink.post(down, to: destination)
        sink.post(up, to: destination)
        return true
    }

    @discardableResult
    public func keyDown(_ chord: MacKeyChord, mode: MacEventMode, pid: pid_t?) -> Bool {
        guard let stroke = MacChordResolver.resolve(chord, layout: layoutProvider()) else { return false }
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let down = keyEvent(stroke, down: true) else { return false }
        sink.post(down, to: destination)
        lock.withLock { state in
            state.heldKeys.append(HeldKey(keyCode: stroke.keyCode, flags: stroke.flags, pid: destination))
        }
        return true
    }

    @discardableResult
    public func keyUp(_ chord: MacKeyChord, mode: MacEventMode, pid: pid_t?) -> Bool {
        guard let stroke = MacChordResolver.resolve(chord, layout: layoutProvider()) else { return false }
        let destination = destination(mode: mode, pid: pid)
        guard let up = keyEvent(stroke, down: false) else { return false }
        sink.post(up, to: destination)
        lock.withLock { state in
            if let index = state.heldKeys.lastIndex(where: {
                $0.keyCode == stroke.keyCode && $0.pid == destination
            }) {
                state.heldKeys.remove(at: index)
            }
        }
        return true
    }

    // MARK: - Pointer

    @discardableResult
    public func move(to point: CGPoint, mode: MacEventMode, pid: pid_t?) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let event = mouseEvent(type: .mouseMoved, point: point, button: .left, clickState: 0) else {
            return false
        }
        sink.post(event, to: destination)
        updateHeldMouse(point: point, pid: destination)
        return true
    }

    @discardableResult
    public func click(
        at point: CGPoint,
        button: MacMouseButton = .left,
        count: Int = 1,
        mode: MacEventMode,
        pid: pid_t?
    ) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        let clicks = max(1, count)
        if mode == .drive, let moved = mouseEvent(type: .mouseMoved, point: point, button: .left, clickState: 0) {
            sink.post(moved, to: destination)
        }
        for clickIndex in 1...clicks {
            guard let down = mouseEvent(
                type: button.downType,
                point: point,
                button: button.cgButton,
                clickState: Int64(clickIndex)
            ),
                let up = mouseEvent(
                    type: button.upType,
                    point: point,
                    button: button.cgButton,
                    clickState: Int64(clickIndex)
                ) else {
                return false
            }
            sink.post(down, to: destination)
            sink.post(up, to: destination)
        }
        return true
    }

    @discardableResult
    public func drag(
        from start: CGPoint,
        to end: CGPoint,
        button: MacMouseButton = .left,
        steps: Int = 8,
        mode: MacEventMode,
        pid: pid_t?
    ) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let moved = mouseEvent(type: .mouseMoved, point: start, button: .left, clickState: 0),
              let down = mouseEvent(type: button.downType, point: start, button: button.cgButton, clickState: 1) else {
            return false
        }
        sink.post(moved, to: destination)
        sink.post(down, to: destination)
        lock.withLock { state in
            state.heldMouse.append(HeldMouse(button: button, pid: destination, lastPoint: start))
        }
        let count = max(1, steps)
        for step in 1...count {
            let fraction = CGFloat(step) / CGFloat(count)
            let point = CGPoint(
                x: start.x + (end.x - start.x) * fraction,
                y: start.y + (end.y - start.y) * fraction
            )
            guard let dragged = mouseEvent(
                type: button.draggedType,
                point: point,
                button: button.cgButton,
                clickState: 1
            ) else {
                return false
            }
            sink.post(dragged, to: destination)
            updateHeldMouse(point: point, pid: destination)
        }
        guard let up = mouseEvent(type: button.upType, point: end, button: button.cgButton, clickState: 1) else {
            return false
        }
        sink.post(up, to: destination)
        lock.withLock { state in
            if let index = state.heldMouse.lastIndex(where: { $0.button == button && $0.pid == destination }) {
                state.heldMouse.remove(at: index)
            }
        }
        return true
    }

    @discardableResult
    public func holdMouse(at point: CGPoint, button: MacMouseButton = .left, mode: MacEventMode, pid: pid_t?) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let down = mouseEvent(
            type: button.downType,
            point: point,
            button: button.cgButton,
            clickState: 1
        ) else {
            return false
        }
        sink.post(down, to: destination)
        lock.withLock { state in
            state.heldMouse.append(HeldMouse(button: button, pid: destination, lastPoint: point))
        }
        return true
    }

    @discardableResult
    public func releaseMouse(
        at point: CGPoint? = nil,
        button: MacMouseButton = .left,
        mode: MacEventMode,
        pid: pid_t?
    ) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        let held: HeldMouse? = lock.withLock { state in
            guard let index = state.heldMouse.lastIndex(where: { $0.button == button && $0.pid == destination }) else {
                return nil
            }
            return state.heldMouse.remove(at: index)
        }
        guard let held else { return false }
        let location = point ?? held.lastPoint
        guard let up = mouseEvent(
            type: button.upType,
            point: location,
            button: button.cgButton,
            clickState: 1
        ) else {
            return false
        }
        sink.post(up, to: destination)
        return true
    }

    @discardableResult
    public func scroll(
        deltaX: Int32,
        deltaY: Int32,
        at point: CGPoint? = nil,
        mode: MacEventMode,
        pid: pid_t?
    ) -> Bool {
        let destination = destination(mode: mode, pid: pid)
        if mode == .background, destination == nil { return false }
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: deltaY,
            wheel2: deltaX,
            wheel3: 0
        ) else {
            return false
        }
        if let point {
            event.location = point
        }
        MacEventMarker.apply(to: event)
        sink.post(event, to: destination)
        return true
    }

    // MARK: - Held state

    /// Lifts every held key and mouse button, whichever mode posted it.
    public func releaseAll() {
        let snapshot: (keys: [HeldKey], mouse: [HeldMouse]) = lock.withLock { state in
            let result = (state.heldKeys, state.heldMouse)
            state.heldKeys.removeAll()
            state.heldMouse.removeAll()
            return result
        }
        for key in snapshot.keys {
            let stroke = MacKeyStroke(keyCode: key.keyCode, flags: key.flags)
            if let up = keyEvent(stroke, down: false) {
                sink.post(up, to: key.pid)
            }
        }
        for mouse in snapshot.mouse {
            let location: CGPoint
            if mouse.pid == nil {
                location = CGEvent(source: nil)?.location ?? mouse.lastPoint
            } else {
                location = mouse.lastPoint
            }
            if let up = mouseEvent(
                type: mouse.button.upType,
                point: location,
                button: mouse.button.cgButton,
                clickState: 1
            ) {
                sink.post(up, to: mouse.pid)
            }
        }
    }

    public var heldKeyCount: Int {
        lock.withLock { $0.heldKeys.count }
    }

    public var heldMouseCount: Int {
        lock.withLock { $0.heldMouse.count }
    }

    // MARK: - Event construction

    private func destination(mode: MacEventMode, pid: pid_t?) -> pid_t? {
        switch mode {
        case .background: pid
        case .drive: nil
        }
    }

    private func keyEvent(_ stroke: MacKeyStroke, down: Bool) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: down) else {
            return nil
        }
        event.flags = stroke.flags
        MacEventMarker.apply(to: event)
        return event
    }

    private func mouseEvent(
        type: CGEventType,
        point: CGPoint,
        button: CGMouseButton,
        clickState: Int64
    ) -> CGEvent? {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        ) else {
            return nil
        }
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
        MacEventMarker.apply(to: event)
        return event
    }

    private func updateHeldMouse(point: CGPoint, pid: pid_t?) {
        lock.withLock { state in
            for index in state.heldMouse.indices where state.heldMouse[index].pid == pid {
                state.heldMouse[index].lastPoint = point
            }
        }
    }
}
