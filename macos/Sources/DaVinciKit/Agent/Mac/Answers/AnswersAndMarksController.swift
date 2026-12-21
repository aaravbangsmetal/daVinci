import AppKit
import CoreGraphics
import Foundation

public enum AskSurfaceKind: String, Equatable, Sendable {
    case answer
    case confirmation
    case mark
    case bubble
}

public struct AskSurfaceInfo: Equatable, Sendable {
    public let id: String
    public let kind: AskSurfaceKind
    public let anchor: SurfaceAnchor
    public let frame: CGRect

    public init(id: String, kind: AskSurfaceKind, anchor: SurfaceAnchor, frame: CGRect) {
        self.id = id
        self.kind = kind
        self.anchor = anchor
        self.frame = frame
    }
}

/// The app's one `AskSurfaces` implementation: answer cards, the confirmation
/// card and the marks drawn in P21.5's companion overlay. All anchors and
/// frames are global AppKit screen points; callers map frame pixels first.
@MainActor
public final class AnswersAndMarksController: NSObject, AskSurfaces {
    public static let shared = AnswersAndMarksController()

    public var settings: AskDisplaySettings {
        didSet { settingsChanged() }
    }
    public let companion: CompanionOverlay
    private let marks: MarksController

    /// The current turn's element table, used to resolve `#N` anchors and
    /// targets.
    public var elements: [Element] = [] {
        didSet { marks.elements = elements }
    }
    /// Tests and the loop can supply the pane's frame for `pane <id>` anchors.
    public var paneFrameProvider: ((String) -> CGRect?)?
    /// Overrides the synchronous/async window frame read for tests.
    public var windowFrameProvider: (() -> CGRect?)? {
        get { marks.windowFrameProvider }
        set { marks.windowFrameProvider = newValue }
    }
    /// Tests replace the system typing path; nil posts events to the app the
    /// person was in.
    public var insertHandler: ((String) -> Bool)?
    /// The gate context used by Insert; callers can supply the target app's
    /// state. The person's click on Insert satisfies a confirmation.
    public var insertContext = GateContext()

    private var cards: [String: AnswerCard] = [:]
    private var confirmations: [String: ConfirmationCard] = [:]
    private var order: [String] = []
    private var kinds: [String: AskSurfaceKind] = [:]
    private var anchors: [String: SurfaceAnchor] = [:]
    private var sayIDs: Set<String> = []
    private var counter = 0
    private var settingsObserver: UUID?
    private var insertTargetPID: pid_t?
    private var keyMonitor: Any?

    public init(
        settings: AskDisplaySettings = AskDisplaySettings(),
        companion: CompanionOverlay = .shared
    ) {
        self.settings = settings
        self.companion = companion
        self.marks = MarksController(companion: companion)
        super.init()
    }

    /// Follow the config file and the companion's settings at launch.
    public func start() {
        guard settingsObserver == nil else { return }
        settingsObserver = AskSettingsStore.shared.observe { [weak self] next in
            self?.settings = next
        }
        AskSettingsStore.shared.start()
        companion.start()
    }

    // MARK: AskSurfaces

    public var colorNames: [String] { SurfaceColorPalette.names }

    public func show(_ step: Step, anchor: SurfaceAnchor) -> String {
        switch step {
        case .say(let text):
            let id = nextID("say")
            sayIDs.insert(id)
            companion.showBubble(text)
            updateKeyMonitor()
            return id
        case .answer(let text, let stepAnchor):
            let effective = stepAnchor == .pointer ? anchor : stepAnchor
            return createCard(text: text, anchor: effective)
        case .point(let target, let label):
            return createMark(kind: .point, target: target, size: nil, radius: nil, label: label, number: nil)
        case .circle(let target, let radius):
            return createMark(kind: .circle, target: target, size: nil, radius: radius, label: nil, number: nil)
        case .highlight(let target, let size):
            return createMark(kind: .highlight, target: target, size: size, radius: nil, label: nil, number: nil)
        case .box(let target, let size, let label):
            return createMark(kind: .box, target: target, size: size, radius: nil, label: label, number: nil)
        case .arrow(let from, let to, let label):
            return createArrow(from: from, to: to, label: label)
        case .step(let number, let target, let label):
            return createMark(kind: .step, target: target, size: nil, radius: nil, label: label, number: number)
        case .note(let target, let text):
            if let target {
                return createMark(kind: .note, target: target, size: nil, radius: nil, label: text, number: nil)
            }
            let pointer = NSEvent.mouseLocation
            let id = nextID("mark")
            let mark = CompanionMark(id: id, kind: .note, rect: CGRect(origin: pointer, size: .zero), label: text)
            registerMark(mark, anchor: .pointer)
            return id
        case .edit(let id, let change):
            edit(id, change)
            return id
        case .move(let id, let anchor):
            move(id, anchor)
            return id
        case .pin(let id):
            pin(id)
            return id
        case .erase(let id):
            erase(id)
            return id
        case .clear:
            clear()
            return "clear"
        default:
            return ""
        }
    }

    public func edit(_ id: String, _ change: SurfaceChange) {
        guard confirmations[id] == nil else { return }
        if let card = cards[id] {
            if let size = change.size, ["small", "regular", "large", "xlarge"].contains(size.lowercased()) {
                card.setSizeOverride(size.lowercased())
                position(card: card)
            }
            if let anchor = change.anchor {
                card.anchor = anchor
                anchors[id] = anchor
                position(card: card)
            }
            return
        }
        if marks.entries[id] != nil {
            var color: String?
            if let requested = change.color?.lowercased(), SurfaceColorNames.names.contains(requested) {
                color = requested
            }
            if let anchor = change.anchor { anchors[id] = anchor }
            marks.update(id: id, colorName: color, anchor: change.anchor)
        }
    }

    public func move(_ id: String, _ anchor: SurfaceAnchor) {
        guard confirmations[id] == nil else { return }
        if let card = cards[id] {
            card.anchor = anchor
            anchors[id] = anchor
            position(card: card)
            return
        }
        if marks.entries[id] != nil {
            anchors[id] = anchor
            marks.update(id: id, anchor: anchor)
        }
    }

    public func pin(_ id: String) {
        guard confirmations[id] == nil else { return }
        marks.pin(id: id)
    }

    public func erase(_ id: String) {
        guard confirmations[id] == nil else { return }
        if let card = cards.removeValue(forKey: id) {
            card.close()
            removeTracking(id)
            updateKeyMonitor()
            return
        }
        if marks.entries[id] != nil {
            marks.erase(id: id)
            removeTracking(id)
            updateKeyMonitor()
            return
        }
        if sayIDs.remove(id) != nil {
            companion.hideBubble()
            updateKeyMonitor()
        }
    }

    public func clear() {
        let cardIDs = Array(cards.keys)
        for id in cardIDs {
            cards[id]?.close()
            cards.removeValue(forKey: id)
            removeTracking(id)
        }
        removeAllMarks()
        companion.hideBubble()
        companion.clear()
        sayIDs.removeAll()
        updateKeyMonitor()
    }

    private func removeAllMarks() {
        let markIDs = order.filter { kinds[$0] == .mark }
        for id in markIDs { removeTracking(id) }
        marks.clear()
    }

    public func surfaceUnderPointer() -> String? {
        let pointer = NSEvent.mouseLocation
        for id in order.reversed() {
            let frame = frame(of: id)
            let hit = frame.insetBy(
                dx: -DesignTokens.Companion.pointRingRadius,
                dy: -DesignTokens.Companion.pointRingRadius
            )
            if hit.contains(pointer) { return id }
        }
        return nil
    }

    public func newest() -> String? {
        order.last
    }

    // MARK: Extended queries

    public func list() -> [AskSurfaceInfo] {
        order.compactMap { id in
            guard let kind = kinds[id], let anchor = anchors[id] else { return nil }
            return AskSurfaceInfo(id: id, kind: kind, anchor: anchor, frame: frame(of: id))
        }
    }

    public func window(forID id: String) -> NSWindow? {
        if let card = cards[id] { return card.panel }
        if let confirmation = confirmations[id] { return confirmation.panel }
        return nil
    }

    public func question(forID id: String) -> String? {
        confirmations[id]?.question
    }

    public func answerText(forID id: String) -> String? {
        cards[id]?.markdown
    }

    public func currentSizeName(forID id: String) -> String? {
        guard let card = cards[id] else { return nil }
        let name = (card.sizeOverride ?? card.defaultSize).lowercased()
        return ["small", "regular", "large", "xlarge"].contains(name) ? name : "regular"
    }

    public var isFollowingMarksWindow: Bool { marks.isFollowingWindow }

    public func refreshMarksWindow() {
        marks.refreshWindowFrame()
    }

    /// The live confirmation card's Allow/Deny action, also used by tests.
    public func respond(to id: String, allow: Bool) {
        guard let confirmation = confirmations[id] else { return }
        if allow {
            confirmation.allow()
        } else {
            confirmation.deny()
        }
    }

    /// Show the fixed confirmation card for P20.2. It cannot be edited,
    /// moved, pinned, erased or cleared by steps.
    @discardableResult
    public func showConfirmation(
        question: String,
        anchor: SurfaceAnchor = .pointer,
        onAllow: @escaping @MainActor () -> Void,
        onDeny: (() -> Void)? = nil
    ) -> String {
        captureInsertTarget()
        let id = nextID("confirm")
        let card = ConfirmationCard(id: id, question: question, anchor: anchor)
        card.onAllow = { [weak self] in
            self?.removeConfirmation(id)
            onAllow()
        }
        card.onDeny = { [weak self] in
            self?.removeConfirmation(id)
            onDeny?()
        }
        confirmations[id] = card
        kinds[id] = .confirmation
        anchors[id] = anchor
        order.append(id)
        position(confirmation: card)
        card.show()
        updateKeyMonitor()
        return id
    }

    /// Insert answer text into the field the person was in, through the gate.
    /// Returns true when the text was handed to the insert path.
    @discardableResult
    public func insert(_ text: String) -> Bool {
        let verdict = Gate.check(.typeText(text), context: insertContext)
        if case .deny = verdict { return false }
        // A confirmation verdict is satisfied by the person's click on Insert.
        if let handler = insertHandler {
            return handler(text)
        }
        let pid = insertTargetPID
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        return Self.postText(text, to: pid)
    }

    /// Esc on the key card closes or denies it; otherwise Esc clears marks.
    public func handleEscape() {
        if let key = NSApp.keyWindow as? AskPanel {
            if let id = cards.first(where: { $0.value.panel === key })?.key {
                erase(id)
                return
            }
            if let confirmation = confirmations.first(where: { $0.value.panel === key })?.value {
                confirmation.deny()
                return
            }
        }
        if !marks.isEmpty {
            removeAllMarks()
            updateKeyMonitor()
        }
    }

    // MARK: Card wiring

    private func createCard(text: String, anchor: SurfaceAnchor) -> String {
        captureInsertTarget()
        let id = nextID("card")
        let card = AnswerCard(
            id: id,
            markdown: text,
            anchor: anchor,
            defaultSize: settings.answerTextSize
        )
        card.onClose = { [weak self] id in self?.erase(id) }
        card.onInsert = { [weak self] text in _ = self?.insert(text) }
        cards[id] = card
        kinds[id] = .answer
        anchors[id] = anchor
        order.append(id)
        position(card: card)
        card.show()
        updateKeyMonitor()
        return id
    }

    private func removeConfirmation(_ id: String) {
        if let confirmation = confirmations.removeValue(forKey: id) {
            confirmation.close()
        }
        removeTracking(id)
        updateKeyMonitor()
    }

    private func removeTracking(_ id: String) {
        order.removeAll { $0 == id }
        kinds.removeValue(forKey: id)
        anchors.removeValue(forKey: id)
    }

    private func frame(of id: String) -> CGRect {
        if let card = cards[id] { return card.frame }
        if let confirmation = confirmations[id] { return confirmation.frame }
        if let entry = marks.entries[id] { return entry.mark.rect }
        return .zero
    }

    private func resolve(_ anchor: SurfaceAnchor) -> CGRect {
        SurfaceGeometry.anchorRect(
            anchor,
            elements: elements,
            windowFrame: marks.currentWindowFrame,
            paneFrame: paneFrameProvider
        )
    }

    private func position(card: AnswerCard) {
        let anchorRect = resolve(card.anchor)
        card.setFrameOrigin(origin(for: card.frame.size, anchorRect: anchorRect))
    }

    private func position(confirmation: ConfirmationCard) {
        let anchorRect = resolve(confirmation.anchor)
        confirmation.setFrameOrigin(origin(for: confirmation.frame.size, anchorRect: anchorRect))
    }

    private func origin(for size: CGSize, anchorRect: CGRect) -> CGPoint {
        let center = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
        let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSScreen.screens.first?.frame ?? .zero
        let gap = DesignTokens.AskCard.anchorGap
        let inset = DesignTokens.AskCard.screenInset
        var x = anchorRect.maxX + gap
        if x + size.width > visible.maxX - inset {
            let left = anchorRect.minX - gap - size.width
            if left >= visible.minX + inset {
                x = left
            }
        }
        var y = center.y - size.height / 2
        let minX = visible.minX + inset
        let maxX = max(minX, visible.maxX - inset - size.width)
        let minY = visible.minY + inset
        let maxY = max(minY, visible.maxY - inset - size.height)
        x = min(max(minX, x), maxX)
        y = min(max(minY, y), maxY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    // MARK: Marks

    private func createMark(
        kind: CompanionMark.Kind,
        target: StepTarget,
        size: CGSize?,
        radius: Double?,
        label: String?,
        number: Int?
    ) -> String {
        let anchor = anchor(for: target)
        let rect = SurfaceGeometry.markRect(
            kind: kind,
            target: target,
            size: size,
            radius: radius,
            elements: elements
        )
        let id = nextID("mark")
        let mark = CompanionMark(
            id: id,
            kind: kind,
            rect: rect,
            label: label,
            colorName: nil,
            number: number
        )
        registerMark(mark, anchor: anchor)
        return id
    }

    private func createArrow(from: StepTarget, to: StepTarget?, label: String?) -> String {
        let fromPoint = SurfaceGeometry.point(for: from, elements: elements)
        let toPoint: CGPoint
        if let to {
            toPoint = SurfaceGeometry.point(for: to, elements: elements)
        } else {
            toPoint = CGPoint(
                x: fromPoint.x + DesignTokens.AskCard.arrowDefaultLength,
                y: fromPoint.y
            )
        }
        let rect = CGRect(
            x: fromPoint.x,
            y: fromPoint.y,
            width: toPoint.x - fromPoint.x,
            height: toPoint.y - fromPoint.y
        )
        let id = nextID("mark")
        let mark = CompanionMark(
            id: id,
            kind: .arrow,
            rect: rect,
            label: label,
            colorName: nil,
            number: nil
        )
        registerMark(mark, anchor: anchor(for: from))
        return id
    }

    private func registerMark(_ mark: CompanionMark, anchor: SurfaceAnchor) {
        let id = marks.add(mark: mark, anchor: anchor)
        kinds[id] = .mark
        anchors[id] = anchor
        order.append(id)
        updateKeyMonitor()
    }

    private func anchor(for target: StepTarget) -> SurfaceAnchor {
        switch target {
        case .element(let index): return .element(index)
        case .point(let point): return .point(point)
        }
    }

    // MARK: Settings and insertion target

    private func settingsChanged() {
        for card in cards.values {
            card.setDefaultSize(settings.answerTextSize)
            position(card: card)
        }
    }

    private func captureInsertTarget() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        insertTargetPID = app.processIdentifier
    }

    private static func postText(_ text: String, to pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let units = Array(text.utf16)
        guard !units.isEmpty else { return false }
        var index = 0
        while index < units.count {
            let end = min(units.count, index + 20)
            let chunk = Array(units[index..<end])
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                else { return false }
                chunk.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
                    }
                }
                event.postToPid(pid)
            }
            index = end
        }
        return true
    }

    private func nextID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)-\(counter)"
    }

    // MARK: Esc monitor

    private var hasAnySurface: Bool {
        !cards.isEmpty || !confirmations.isEmpty || !marks.isEmpty
    }

    private func updateKeyMonitor() {
        if hasAnySurface {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == 53,
                   event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                {
                    let before = self.hasAnySurface
                    self.handleEscape()
                    return self.hasAnySurface == before ? event : nil
                }
                return event
            }
        } else if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
