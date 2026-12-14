import AppKit

/// The menu target for user-initiated updates. A build without a feed URL and
/// public key leaves the item disabled; no network access happens until the
/// user chooses the command.
@MainActor
public final class UpdateMenuController: NSObject, NSMenuItemValidation {
    public static let shared = UpdateMenuController()

    public var channel: UpdateChannel = .stable {
        didSet {
            guard oldValue != channel, controller?.isBusy != true else { return }
            controller = nil
        }
    }

    private var controller: UpdateController?

    private override init() {
        super.init()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard UpdateConfiguration.current(for: channel) != nil else { return false }
        guard (try? UpdateBundleIdentity.read(from: Bundle.main.bundleURL)) != nil else {
            return false
        }
        return controller?.isBusy != true
    }

    @objc public func checkForUpdates(_ sender: Any?) {
        guard let controller = makeController() else {
            present(
                message: "Updates are not configured",
                details: "This build has no signed update feed."
            )
            return
        }
        controller.checkForUpdates()
    }

    private func makeController() -> UpdateController? {
        if let controller { return controller }
        let bundleURL = Bundle.main.bundleURL
        guard let configuration = UpdateConfiguration.current(for: channel),
              let current = try? UpdateBundleIdentity.read(from: bundleURL)
        else {
            return nil
        }
        let controller = UpdateController(
            configuration: configuration,
            currentBundleURL: bundleURL,
            current: current,
            channel: channel
        )
        controller.onStateChange = { [weak self] state in
            self?.render(state)
        }
        self.controller = controller
        return controller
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
                controller?.downloadAndInstall(manifest)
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
