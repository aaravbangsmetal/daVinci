import AppKit
import SwiftUI

/// The "Add SSH Host…" sheet: one destination field (`user@host:port` or an
/// `ssh://` URL) in a grouped form with Cancel / Add. Keys and other options
/// come from the user's SSH config. Add stays disabled until the text forms a
/// destination the SSH transport accepts.
@MainActor
public final class AddSSHHostSheet: NSObject {
    private let model = AddSSHHostModel()
    private let window: NSWindow
    private var completion: ((SavedMachine?) -> Void)?
    private static var active: AddSSHHostSheet?

    /// Shows the sheet on `window`, or as a standalone panel without one.
    public static func present(on window: NSWindow?, completion: @escaping (SavedMachine?) -> Void) {
        let sheet = AddSSHHostSheet()
        sheet.completion = completion
        active = sheet
        if let window {
            window.beginSheet(sheet.window)
        } else {
            sheet.window.center()
            sheet.window.makeKeyAndOrderFront(nil)
        }
    }

    /// Parses what a user types: `host`, `user@host`, `user@host:port`,
    /// `user@[v6]:port`, optionally as an `ssh://` URL.
    public static func machine(fromDestination text: String) -> SavedMachine? {
        var raw = text.trimmingCharacters(in: .whitespaces)
        if raw.lowercased().hasPrefix("ssh://") { raw = String(raw.dropFirst("ssh://".count)) }
        if raw.hasSuffix("/") { raw.removeLast() }
        guard let host = MachineHost(rawValue: raw),
              RemoteSSHHost(host.sshDestination) != nil
        else { return nil }
        return SavedMachine(host: host, identityFile: nil)
    }

    /// Exposed for tests: the value the current field would save.
    public var pendingMachine: SavedMachine? { model.machine }

    /// Exposed for tests: types `text` as the user would.
    public func enter(_ text: String) { model.destination = text }

    /// Exposed for tests.
    public var canAdd: Bool { model.machine != nil }
    public var contentView: NSView? { window.contentView }
    public var contentSize: NSSize { window.contentView?.fittingSize ?? .zero }

    override public init() {
        let hosting = NSHostingController(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = .preferredContentSize
        window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        super.init()
        hosting.rootView = AnyView(AddSSHHostForm(
            model: model,
            cancel: { [weak self] in self?.finish(nil) },
            add: { [weak self] in self?.finish(self?.model.machine) }
        ))
        window.setContentSize(hosting.view.fittingSize)
    }

    private func finish(_ machine: SavedMachine?) {
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.orderOut(nil)
        }
        let completion = completion
        self.completion = nil
        Self.active = nil
        completion?(machine)
    }
}

@MainActor
final class AddSSHHostModel: ObservableObject {
    @Published var destination = ""
    var machine: SavedMachine? { AddSSHHostSheet.machine(fromDestination: destination) }
}

private struct AddSSHHostForm: View {
    @ObservedObject var model: AddSSHHostModel
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Destination", text: $model.destination, prompt: Text("user@host:port"))
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .onSubmit { if model.machine != nil { add() } }
                } header: {
                    Text("Add SSH Host")
                } footer: {
                    Text("A host, user@host, or ssh:// address. Keys come from your SSH config.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.machine == nil)
            }
            .padding([.horizontal, .bottom])
        }
        .frame(minWidth: Self.fieldWidth)
    }

    /// Wide enough for a typical destination, measured in the system font so
    /// it follows the user's text size rather than a fixed point width.
    private static var fieldWidth: CGFloat {
        let sample = "deploy@build-server.example.com:2222" as NSString
        let text = sample.size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .body)])
        return (text.width * 1.5).rounded()
    }
}
