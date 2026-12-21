import AppKit
import Foundation

/// Watches the configured hold-to-talk chord while Live mode is on. Pressing
/// it interrupts the model's turn and marks the person as talking; releasing
/// it ends the audio turn. It only observes events and never consumes one.
public final class LiveTalkKeyMonitor: @unchecked Sendable {
    private let binding: ShortcutBinding
    private let onPress: @Sendable () -> Void
    private let onRelease: @Sendable () -> Void
    private let lock = NSLock()
    private var monitors: [Any] = []
    private var isDown = false

    public init?(
        talkKey: String,
        onPress: @escaping @Sendable () -> Void,
        onRelease: @escaping @Sendable () -> Void
    ) {
        guard let binding = try? ShortcutBinding.parse(talkKey) else { return nil }
        self.binding = binding
        self.onPress = onPress
        self.onRelease = onRelease
        install()
    }

    private func install() {
        let binding = self.binding
        let press: @Sendable (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            guard binding.matches(event: event) else { return }
            self.lock.lock()
            let first = !self.isDown
            self.isDown = true
            self.lock.unlock()
            if first { self.onPress() }
        }
        let release: @Sendable (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            guard event.keyCode == binding.key.keyCode else { return }
            self.lock.lock()
            let wasDown = self.isDown
            self.isDown = false
            self.lock.unlock()
            if wasDown { self.onRelease() }
        }
        if let globalDown = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: press) {
            monitors.append(globalDown)
        }
        if let globalUp = NSEvent.addGlobalMonitorForEvents(matching: [.keyUp], handler: release) {
            monitors.append(globalUp)
        }
        if let localDown = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { event in
            press(event)
            return event
        }) {
            monitors.append(localDown)
        }
        if let localUp = NSEvent.addLocalMonitorForEvents(matching: [.keyUp], handler: { event in
            release(event)
            return event
        }) {
            monitors.append(localUp)
        }
    }

    public func stop() {
        lock.lock()
        let current = monitors
        monitors.removeAll()
        isDown = false
        lock.unlock()
        for monitor in current {
            NSEvent.removeMonitor(monitor)
        }
    }

    deinit {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
    }
}
