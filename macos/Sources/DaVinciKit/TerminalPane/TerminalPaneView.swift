import AppKit
import CDavinci
import Input
import TerminalView

/// The pane surface: it owns the frame source, forwards committed text and
/// keys to the C client, and reports its measured size back to the daemon.
@MainActor
public final class TerminalPaneView: TerminalInputView, TerminalFrameSource, TerminalInputSink {
    public let client: DavinciClient
    public let surface: TerminalView
    public private(set) var streamID: UInt64 = 0
    public private(set) var dirtyRows: [UInt32] = []
    public var onError: ((DavinciClientError) -> Void)?

    private var lastSize: PaneViewSize?

    public init(client: DavinciClient) {
        self.client = client
        self.surface = TerminalView(frame: .zero)
        super.init(frame: .zero, sink: nil, optionAsAlt: .none, contentView: surface)
        sink = self
        surface.frameSource = self
        surface.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    /// Apply font and palette values from the settings file. The daemon is told
    /// the new view size after the cell metrics change.
    public func apply(fontFamily: String, fontSize: Double, theme: TerminalThemeVariant) {
        let family = fontFamily.isEmpty ? "Menlo" : fontFamily
        let size = CGFloat(min(72, max(8, fontSize)))
        surface.apply(font: TerminalFont(family: family, size: size))
        surface.apply(theme: theme)
        lastSize = nil
        layout()
    }

    public func apply(theme: TerminalThemeVariant) {
        surface.apply(theme: theme)
    }

    public func begin(streamID: UInt64) {
        self.streamID = streamID
        lastSize = measuredViewSize()
        surface.invalidateFrame()
    }

    public func refresh() {
        surface.invalidateFrame()
    }

    public func measuredViewSize() -> PaneViewSize {
        let metrics = surface.renderer.metrics
        let scale = max(1, window?.backingScaleFactor ?? 2)
        let bounds = surface.bounds.isEmpty ? frame : surface.bounds
        let columns = max(2, min(2000, Int(bounds.width / metrics.cellWidth)))
        let rows = max(1, min(1000, Int(bounds.height / metrics.cellHeight)))
        return PaneViewSize(
            cols: columns,
            rows: rows,
            cellWidth: Int((metrics.cellWidth * scale).rounded(.up)),
            cellHeight: Int((metrics.cellHeight * scale).rounded(.up))
        )
    }

    public override func layout() {
        super.layout()
        guard streamID != 0 else { return }
        let size = measuredViewSize()
        guard size != lastSize else { return }
        lastSize = size
        do {
            try client.setViewSize(streamID: streamID, size: size)
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        if window.firstResponder == nil || window.firstResponder === window {
            window.makeFirstResponder(self)
        }
    }

    @objc public func paste(_ sender: Any?) {
        guard streamID != 0,
              let text = NSPasteboard.general.string(forType: .string),
              !text.isEmpty
        else { return }
        do {
            try client.sendPaste(streamID: streamID, text: text)
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }

    // MARK: - TerminalFrameSource

    public func acquireFrame() -> TerminalFrame? {
        guard streamID != 0,
              let acquired = client.acquireTerminalFrame(streamID: streamID)
        else { return nil }
        dirtyRows = acquired.1
        return acquired.0
    }

    public func releaseFrame() {}

    // MARK: - TerminalInputSink

    public func send(_ event: TerminalInputEvent) {
        guard streamID != 0 else { return }
        do {
            switch event {
            case .text(let text):
                try client.sendText(streamID: streamID, text: text)
            case .key(let key):
                try client.sendKey(streamID: streamID, event: key)
            }
        } catch let error as DavinciClientError {
            onError?(error)
        } catch {
            onError?(.status(DAVINCI_NOT_CONNECTED.rawValue))
        }
    }
}
