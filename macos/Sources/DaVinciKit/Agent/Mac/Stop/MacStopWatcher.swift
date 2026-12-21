import CoreGraphics
import Foundation
import os

/// The listen-only event tap that watches every key-down and pointer event.
/// It never consumes an event; it only reads the marker and forwards what it
/// sees to `MacStopDetector`.
public final class MacStopWatcher: @unchecked Sendable {
    public static let shared = MacStopWatcher()

    private struct State {
        var detector = MacStopDetector()
        var handler: (@Sendable (MacStopReason) -> Void)?
        var running = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let tap = MacStopTapThread()

    public init() {
        tap.callback = { [weak self] type, event in
            self?.receive(type: type, event: event)
        }
    }

    public func setHandler(_ handler: @escaping @Sendable (MacStopReason) -> Void) {
        lock.withLock { $0.handler = handler }
    }

    public func setDriveActive(_ active: Bool) {
        lock.withLock { $0.detector.driveActive = active }
    }

    public var isDriveActive: Bool {
        lock.withLock { $0.detector.driveActive }
    }

    /// Creates the event tap on its own thread. Returns false when the
    /// process lacks input-monitoring or Accessibility permission; the rest
    /// of the app keeps working.
    @discardableResult
    public func start() -> Bool {
        let alreadyRunning = lock.withLock { state -> Bool in
            guard !state.running else { return true }
            state.running = true
            return false
        }
        if alreadyRunning { return true }
        let started = tap.start()
        if !started {
            lock.withLock { $0.running = false }
        }
        return started
    }

    public func stop() {
        tap.stop()
        lock.withLock { $0.running = false }
    }

    public var isRunning: Bool {
        lock.withLock { $0.running }
    }

    fileprivate func receive(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tap.reenable()
            return
        }
        let kind: MacStopEventKind?
        switch type {
        case .keyDown:
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            kind = .keyDown(code)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            kind = .mouseMoved
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            kind = .mouseDown
        case .scrollWheel:
            kind = .scroll
        default:
            kind = nil
        }
        guard let kind else { return }
        let isOurs = MacEventMarker.isOurs(event)
        let time = ProcessInfo.processInfo.systemUptime
        let (reason, handler) = lock.withLock { state -> (MacStopReason?, (@Sendable (MacStopReason) -> Void)?) in
            let signal = state.detector.handle(kind, isOurs: isOurs, time: time)
            return (signal, state.handler)
        }
        if let reason {
            handler?(reason)
        }
    }
}

/// Owns the event-tap port and its run loop on a dedicated thread.
private final class MacStopTapThread: @unchecked Sendable {
    var callback: (@Sendable (CGEventType, CGEvent) -> Void)?

    private let lock = NSLock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?

    func start() -> Bool {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let createdPort = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: macStopTapCallback,
            userInfo: userInfo
        ), let createdSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdPort, 0) else {
            return false
        }
        lock.lock()
        port = createdPort
        source = createdSource
        lock.unlock()

        let thread = Thread { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let port = self.port
            let source = self.source
            self.lock.unlock()
            guard let source else { return }
            let loop = CFRunLoopGetCurrent()
            self.lock.lock()
            self.runLoop = loop
            self.lock.unlock()
            CFRunLoopAddSource(loop, source, .commonModes)
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            CFRunLoopRun()
        }
        thread.name = "davinci.mac.stop"
        thread.start()
        return true
    }

    func stop() {
        lock.lock()
        let loop = runLoop
        let port = port
        runLoop = nil
        self.port = nil
        source = nil
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        if let loop {
            CFRunLoopStop(loop)
        }
    }

    func reenable() {
        lock.lock()
        let port = self.port
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    fileprivate func receive(type: CGEventType, event: CGEvent) {
        callback?(type, event)
    }
}

private func macStopTapCallback(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let userInfo {
        let thread = Unmanaged<MacStopTapThread>.fromOpaque(userInfo).takeUnretainedValue()
        thread.receive(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
