import AppKit

/// The menu target for user-initiated updates. A build without a feed URL and
/// public key leaves the item disabled; no network access happens until the
/// user chooses the command.
@MainActor
public final class UpdateMenuController: NSObject, NSMenuItemValidation {
    public static let shared = UpdateMenuController(model: .shared)

    private let model: UpdateStatusModel
    private let resultHandler: ((UpdateController.State) -> Void)?

    init(model: UpdateStatusModel, resultHandler: ((UpdateController.State) -> Void)? = nil) {
        self.model = model
        self.resultHandler = resultHandler
        super.init()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        model.isConfigured && !model.isBusy
    }

    @objc public func checkForUpdates(_ sender: Any?) {
        guard model.isConfigured else {
            present(
                message: "Updates are not configured",
                details: "This build has no signed update feed."
            )
            return
        }
        model.check { [weak self] state in
            self?.finish(state)
        }
    }

    private func finish(_ state: UpdateController.State) {
        if let resultHandler {
            resultHandler(state)
        } else {
            render(state)
        }
    }

    private func render(_ state: UpdateController.State) {
        switch state {
        case .idle, .checking, .downloading, .installing:
            break

        case .upToDate:
            present(
                message: "daVinci is up to date",
                details: "This is the newest release on your update channel."
            )

        case let .available(manifest):
            let alert = NSAlert()
            alert.messageText = "daVinci \(manifest.version) is available"
            alert.informativeText =
                manifest.notes.isEmpty
                ? "Download and install this release?"
                : manifest.notes
            alert.addButton(withTitle: "Download and Install")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                model.install(manifest) { [weak self] state in
                    self?.finish(state)
                }
            }

        case let .ready(bundleURL):
            let alert = NSAlert()
            alert.messageText = "daVinci is updated"
            alert.informativeText =
                "The new version opens on the next launch. Running sessions and builds keep running."
            alert.addButton(withTitle: "Relaunch Now")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                relaunch(bundleURL)
            }

        case let .failed(message):
            present(message: "The update could not be completed", details: message)
        }
    }

    private func relaunch(_ bundleURL: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: bundleURL,
            configuration: configuration
        ) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    private func present(message: String, details: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = details
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
