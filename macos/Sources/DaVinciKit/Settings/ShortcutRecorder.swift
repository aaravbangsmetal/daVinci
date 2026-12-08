import AppKit
import SwiftUI

/// A borderless button that shows a binding as menu glyphs (`⇧⌘D`) and
/// records the next key chord when clicked. An unbound action reads "None"
/// in secondary text, so the pane stays quiet. Escape cancels, Delete clears.
/// Recording uses a local event monitor so no key reaches the terminal while
/// it runs.
struct ShortcutRecorder: NSViewRepresentable {
    let title: String
    let binding: ShortcutBinding?
    let onChange: (ShortcutBinding?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.toggle(_:)))
        button.isBordered = false
        button.setButtonType(.pushOnPushOff)
        button.font = DesignTokens.Font.body
        button.setContentHuggingPriority(.required, for: .horizontal)
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.binding = binding
        coordinator.onChange = onChange
        coordinator.actionTitle = title
        coordinator.refresh()
    }

    static func dismantleNSView(_ button: NSButton, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var button: NSButton?
        var binding: ShortcutBinding?
        var onChange: (ShortcutBinding?) -> Void = { _ in }
        var actionTitle = ""
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?

        var isRecording: Bool { monitor != nil }

        @objc func toggle(_ sender: NSButton) {
            if isRecording { stop() } else { start() }
        }

        func refresh() {
            guard let button else { return }
            let text = ShortcutRecorderDisplay.title(for: binding, isRecording: isRecording)
            let color = binding == nil && !isRecording
                ? NSColor.secondaryLabelColor
                : NSColor.labelColor
            button.attributedTitle = NSAttributedString(
                string: text,
                attributes: [
                    .font: DesignTokens.Font.body,
                    .foregroundColor: color,
                ]
            )
            button.state = isRecording ? .on : .off
            button.setAccessibilityLabel("\(actionTitle) shortcut")
            button.setAccessibilityValue(isRecording ? "Recording" : (binding?.description ?? "none"))
            button.toolTip = isRecording
                ? "Press a key chord. Escape cancels, Delete clears."
                : "Click to record a shortcut"
        }

        private func start() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event) ? nil : event
            }
            if let window = button?.window {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stop() }
                }
            }
            refresh()
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            refresh()
        }

        /// True when the event was consumed.
        private func handle(_ event: NSEvent) -> Bool {
            let chord = ShortcutBinding(event: event)
            switch ShortcutRecording.outcome(for: chord) {
            case .cancel:
                stop()
            case .clear:
                stop()
                onChange(nil)
            case .record(let recorded):
                stop()
                onChange(recorded)
            case .reject:
                NSSound.beep()
            }
            return true
        }
    }
}

/// The recorder's visible text, kept apart from the button so it is testable
/// without events.
public enum ShortcutRecorderDisplay {
    public static func title(for binding: ShortcutBinding?, isRecording: Bool) -> String {
        if isRecording { return "Type Shortcut\u{2026}" }
        return binding?.display ?? "None"
    }
}

/// What a key chord means while a recorder is listening. Kept apart from the
/// button so the rules are testable without events.
public enum ShortcutRecording: Equatable {
    case cancel
    case clear
    case record(ShortcutBinding)
    case reject

    public static func outcome(for chord: ShortcutBinding?) -> ShortcutRecording {
        guard let chord else { return .reject }
        if chord.modifiers.isEmpty {
            switch chord.key {
            case .escape: return .cancel
            case .delete, .forwardDelete: return .clear
            default: return .reject
            }
        }
        return chord.isValid ? .record(chord) : .reject
    }
}
