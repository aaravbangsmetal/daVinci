import AppKit

/// The old add-host entry point, kept as a thin seam for callers and tests
/// that predate the quick-connect panel. It presents the same panel as
/// File › Add Remote Host…, so there is only one add-host surface.
@MainActor
public final class AddSSHHostSheet: NSObject {
    private let panel = QuickConnectPanel()

    /// Shows the quick-connect panel on `window`, or as a standalone panel
    /// without one. The completion runs only when the user connects; a dismiss
    /// leaves it uncalled, like choosing nothing in the old sheet.
    public static func present(on window: NSWindow?, completion: @escaping (SavedMachine?) -> Void) {
        QuickConnectPanel.present(from: window) { machine in
            completion(machine)
        }
    }

    /// The destination parser used by the panel and by existing callers.
    public static func machine(fromDestination text: String) -> SavedMachine? {
        QuickConnectPanel.machine(fromDestination: text)
    }

    /// Exposed for tests: the value the current field would save.
    public var pendingMachine: SavedMachine? { panel.selectedRow?.machine }

    /// Exposed for tests: types `text` as the user would.
    public func enter(_ text: String) { panel.enter(text) }

    /// Exposed for tests.
    public var canAdd: Bool { pendingMachine != nil }
    public var contentView: NSView? { panel.contentView }
    public var contentSize: NSSize { panel.contentSize }
}
