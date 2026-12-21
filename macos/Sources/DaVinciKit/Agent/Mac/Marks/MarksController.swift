import AppKit
import CoreGraphics
import Foundation

/// Owns the show marks: their anchors, pins, window-follow timer and clipping
/// in the companion overlay.
@MainActor
final class MarksController: NSObject {
    struct Entry {
        var mark: CompanionMark
        var anchor: SurfaceAnchor
        var pinned: Bool
    }

    let companion: CompanionOverlay
    var elements: [Element] = []
    var windowFrameProvider: (() -> CGRect?)?
    private(set) var entries: [String: Entry] = [:]
    private(set) var order: [String] = []
    private var timer: Timer?
    private var lastWindowFrame: CGRect?
    private var pendingRead = false
    private var counter = 0

    init(companion: CompanionOverlay) {
        self.companion = companion
    }

    var isEmpty: Bool { order.isEmpty }

    var isFollowingWindow: Bool { timer != nil }

    var currentWindowFrame: CGRect? { lastWindowFrame }

    func add(mark: CompanionMark, anchor: SurfaceAnchor, pinned: Bool = false) -> String {
        counter += 1
        let id = mark.id.isEmpty ? "mark-\(counter)" : mark.id
        var copy = mark
        copy.id = id
        entries[id] = Entry(mark: copy, anchor: anchor, pinned: pinned)
        order.append(id)
        if windowFrameProvider != nil, lastWindowFrame == nil {
            apply(frame: windowFrameProvider?())
        }
        companion.markClipRect = lastWindowFrame
        companion.setMark(copy, pinned: pinned)
        startFollowingIfNeeded()
        return id
    }

    func update(id: String, colorName: String? = nil, anchor: SurfaceAnchor? = nil) {
        guard var entry = entries[id] else { return }
        if let colorName { entry.mark.colorName = colorName }
        if let anchor {
            entry.anchor = anchor
            entry.mark.rect = movedRect(existing: entry.mark, to: anchor)
        }
        entries[id] = entry
        companion.setMark(entry.mark, pinned: entry.pinned)
    }

    func pin(id: String) {
        guard var entry = entries[id] else { return }
        entry.pinned = true
        entries[id] = entry
        companion.setMark(entry.mark, pinned: true)
    }

    func erase(id: String) {
        entries.removeValue(forKey: id)
        order.removeAll { $0 == id }
        companion.removeMark(id)
        if order.isEmpty {
            stopFollowing()
            companion.markClipRect = nil
        }
    }

    func clear() {
        for id in order { companion.removeMark(id) }
        entries.removeAll()
        order.removeAll()
        stopFollowing()
        companion.markClipRect = nil
    }

    func info() -> [(id: String, kind: CompanionMark.Kind, anchor: SurfaceAnchor, frame: CGRect)] {
        order.compactMap { id in
            guard let entry = entries[id] else { return nil }
            return (id, entry.mark.kind, entry.anchor, entry.mark.rect)
        }
    }

    func movedRect(existing: CompanionMark, to anchor: SurfaceAnchor) -> CGRect {
        let anchorRect = SurfaceGeometry.anchorRect(
            anchor,
            elements: elements,
            windowFrame: lastWindowFrame,
            paneFrame: nil
        )
        let center = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
        switch existing.kind {
        case .point:
            return anchorRect
        case .circle, .step, .note:
            let size = existing.rect.size
            return CGRect(
                x: center.x - size.width / 2,
                y: center.y - size.height / 2,
                width: size.width,
                height: size.height
            )
        case .highlight, .box, .arrow:
            return CGRect(origin: anchorRect.origin, size: existing.rect.size)
        }
    }

    // MARK: Window following

    private func startFollowingIfNeeded() {
        guard timer == nil else { return }
        refreshWindowFrame()
        let timer = Timer(
            timeInterval: DesignTokens.AskCard.markFollowInterval,
            target: self,
            selector: #selector(timerFired),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopFollowing() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func timerFired() {
        refreshWindowFrame()
    }

    func refreshWindowFrame() {
        guard !order.isEmpty else { return }
        if let provider = windowFrameProvider {
            apply(frame: provider())
            return
        }
        guard !pendingRead else { return }
        pendingRead = true
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0
        AXWindowFrameSource.shared.read(frontmostPID: pid, primaryHeight: primaryHeight) { [weak self] frame in
            guard let self else { return }
            self.pendingRead = false
            self.apply(frame: frame)
        }
    }

    private func apply(frame: CGRect?) {
        guard let frame else {
            companion.markClipRect = nil
            return
        }
        let previous = lastWindowFrame
        lastWindowFrame = frame
        companion.markClipRect = frame
        guard let previous, previous != frame else { return }
        let dx = frame.origin.x - previous.origin.x
        let dy = frame.origin.y - previous.origin.y
        guard dx != 0 || dy != 0 else { return }
        for id in order {
            guard var entry = entries[id] else { continue }
            entry.mark.rect = entry.mark.rect.offsetBy(dx: dx, dy: dy)
            entries[id] = entry
            companion.setMark(entry.mark, pinned: entry.pinned)
        }
    }
}
