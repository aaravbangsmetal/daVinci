import Foundation

/// A browser pane the workspace already has in a remote window.
public struct RemoteBrowserPane: Equatable, Sendable {
    public let id: UUID
    public let url: URL?

    public init(id: UUID, url: URL?) {
        self.id = id
        self.url = url
    }
}

/// The workspace seam for remote browser panes.
///
/// The coordinator reserves a pane identifier before starting a forward, so a
/// failed launch or a refused placement cannot leave a forward without a pane.
/// Placement, focus and movement stay in the workspace.
@MainActor
public protocol RemoteBrowserHost: AnyObject {
    /// A new identifier for a pane the workspace is about to place. This must
    /// not mutate the workspace.
    func makeRemoteBrowserPaneID() -> UUID

    /// Browser panes in the machine's windows. The coordinator uses its own
    /// forward records for matching, so this is informative for the host.
    func remoteBrowserPanes(machine: RemoteSSHHost) -> [RemoteBrowserPane]

    /// Place and load a browser pane beside `terminal`. Returns false when the
    /// workspace refuses, for example because it reached its pane limit.
    func openRemoteBrowserPane(
        id: UUID,
        machine: RemoteSSHHost,
        beside terminal: UUID,
        url: URL,
        dataStore: BrowserDataStoreKind
    ) -> Bool

    func focusRemoteBrowserPane(_ pane: UUID)
}

public enum RemoteBrowserError: Error, Equatable, Sendable {
    case notLoopback
    case forward(RemoteForwardError)
    case paneRefused
}

/// What one remote link click produced.
public struct RemoteBrowserOpen: Equatable, Sendable {
    public let pane: UUID
    public let localURL: URL
    public let remoteAddress: RemoteLoopbackAddress
    public let localPort: UInt16
    public let portWasRemapped: Bool
    public let reusedPane: Bool
}

/// Routes a loopback link in a remote window to a local browser pane.
///
/// A link means the remote machine, not this one. The coordinator starts
/// `ssh -L` on first use, prefers the remote service's own port, loads the
/// local forwarded URL and remembers which pane owns the forward. A later link
/// to the same remote origin focuses that pane. Closing the pane stops its
/// forwards; refusing the pane stops the forward it reserved.
@MainActor
public final class RemoteBrowserCoordinator {
    private struct Record {
        let machine: RemoteSSHHost
        let address: RemoteLoopbackAddress
        let open: RemoteBrowserOpen
    }

    private let forwarder: RemotePortForwarder
    private let profiles: RemoteBrowserProfileStore
    private let host: any RemoteBrowserHost
    private var records: [UUID: Record] = [:]

    public init(
        host: any RemoteBrowserHost,
        forwarder: RemotePortForwarder = RemotePortForwarder(),
        profiles: RemoteBrowserProfileStore = RemoteBrowserProfileStore()
    ) {
        self.host = host
        self.forwarder = forwarder
        self.profiles = profiles
    }

    public var activeForwardCount: Int {
        forwarder.activeForwardCount
    }

    public var browserPaneCount: Int {
        records.count
    }

    public func dataStore(for machine: RemoteSSHHost) -> BrowserDataStoreKind {
        profiles.profile(for: machine).dataStoreKind
    }

    /// Open `url`, which must be a loopback HTTP(S) URL on `machine`.
    public func open(
        _ url: URL,
        from machine: RemoteSSHHost,
        beside terminal: UUID
    ) throws -> RemoteBrowserOpen {
        guard let address = RemoteLoopback.address(for: url) else {
            throw RemoteBrowserError.notLoopback
        }

        if let existing = records.values.first(where: {
            $0.machine == machine && $0.address == address
        }) {
            host.focusRemoteBrowserPane(existing.open.pane)
            return RemoteBrowserOpen(
                pane: existing.open.pane,
                localURL: existing.open.localURL,
                remoteAddress: existing.open.remoteAddress,
                localPort: existing.open.localPort,
                portWasRemapped: existing.open.portWasRemapped,
                reusedPane: true
            )
        }

        let pane = host.makeRemoteBrowserPaneID()
        let forward: RemotePortForward
        do {
            forward = try forwarder.forward(pane: pane, machine: machine, url: url)
        } catch let error as RemoteForwardError {
            throw RemoteBrowserError.forward(error)
        }

        let placed = host.openRemoteBrowserPane(
            id: pane,
            machine: machine,
            beside: terminal,
            url: forward.localURL,
            dataStore: profiles.profile(for: machine).dataStoreKind
        )
        guard placed else {
            forwarder.close(pane: pane)
            throw RemoteBrowserError.paneRefused
        }

        let open = RemoteBrowserOpen(
            pane: pane,
            localURL: forward.localURL,
            remoteAddress: address,
            localPort: forward.localPort,
            portWasRemapped: forward.portWasRemapped,
            reusedPane: false
        )
        records[pane] = Record(machine: machine, address: address, open: open)
        return open
    }

    /// The pane closed, moved out of its machine window or was replaced.
    public func paneClosed(_ pane: UUID) {
        guard records.removeValue(forKey: pane) != nil else { return }
        forwarder.close(pane: pane)
    }

    /// A whole machine window closed or its connection ended.
    public func machineClosed(_ machine: RemoteSSHHost) {
        for pane in Array(records.keys) where records[pane]?.machine == machine {
            records.removeValue(forKey: pane)
        }
        forwarder.close(machine: machine)
    }

    /// App termination or a forced workspace teardown.
    public func closeAll() {
        records.removeAll()
        forwarder.closeAll()
    }
}
