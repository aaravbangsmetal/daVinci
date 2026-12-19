import AppKit
import Foundation
import Workspace

/// Routes the activity daVinci can detect into its channels: a system
/// notification, the Dock badge and a sound. Progress, bells and child exit
/// status come from `pane.info`. A background bell needs attention. A child
/// that exits unsuccessfully produces a failure even without a progress report.
///
/// The centre owns the per-pane state, so every channel reads one table and
/// the badge count is the number of panes in a badged state. It is
/// `@MainActor` because the Dock tile, the notification centre and `NSSound`
/// are; the routing table itself lives in `ActivityRouting` and is pure.
@MainActor
public final class ActivityNotificationCenter {
    public static let shared = ActivityNotificationCenter(observesActivation: true)

    /// When a program's progress report has to have lasted before its end is
    /// Done. It is the same ten seconds the finished-command policy uses.
    public static var doneThreshold: TimeInterval { FinishedNoticePolicy.defaultThreshold }

    public private(set) var preferences: NotificationPreferences
    /// Installed by the app: checks the live system authorisation, then posts.
    public var deliver: ((FinishedNotice) -> Void)?
    /// Plays one system sound at the volume. Tests record the calls.
    public var playSound: ((String, Int) -> Bool)?
    /// Writes the Dock badge, or nil to clear it.
    public var setBadge: ((String?) -> Void)?
    /// Only post a system notification while the app is not focused.
    public var isAppActive: () -> Bool
    public var now: () -> Date

    private struct Sample {
        var started: Date
        var state: ActivityState
    }

    private var samples: [PaneID: Sample] = [:]
    private var titles: [PaneID: String] = [:]
    private var bellCounts: [PaneID: UInt64] = [:]
    private var observedExits: Set<PaneID> = []
    private var closedExits: [PaneID: Date] = [:]
    /// The panes currently counted in each state. Working is live membership;
    /// Attention, Failed and Done stay until the user views the app.
    private var pending: [ActivityState: Set<PaneID>] = [:]

    private init(observesActivation: Bool) {
        preferences = .default
        isAppActive = { NSApp.isActive }
        now = Date.init
        let player = SystemSoundPlayer()
        playSound = { [player] name, volume in
            player.play(name, volume: volume)
        }
        setBadge = { label in
            NSApp.dockTile.badgeLabel = label
        }
        if observesActivation {
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    ActivityNotificationCenter.shared.viewed()
                }
            }
        }
    }

    /// A centre with its own recorders, for the checks.
    public init(
        preferences: NotificationPreferences = .default,
        deliver: ((FinishedNotice) -> Void)? = nil,
        playSound: ((String, Int) -> Bool)? = nil,
        setBadge: ((String?) -> Void)? = nil,
        isAppActive: @escaping () -> Bool = { false },
        now: @escaping () -> Date = Date.init
    ) {
        self.preferences = preferences
        self.deliver = deliver
        self.playSound = playSound
        self.setBadge = setBadge
        self.isAppActive = isAppActive
        self.now = now
    }

    // MARK: - Configuration

    /// Applies a new configuration. A master switch change re-counts the live
    /// states at once, so the Dock follows the pane without waiting for an
    /// event.
    public func apply(_ next: NotificationPreferences) {
        guard next != preferences else { return }
        preferences = next
        refreshBadge()
    }

    /// Connects the real Notification Center. It is kept out of the checks,
    /// which inject their own recorder, so the test runner never asks the
    /// system for authorisation.
    public func configureSystemDelivery(onActivate: @escaping (PaneID) -> Void = { _ in }) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let presenter = SystemFinishedNoticePresenter(onActivate: onActivate)
        deliver = { notice in
            Task { @MainActor in
                let permission = await SystemNotificationPermission().permission()
                guard permission == .allowed else { return }
                presenter.present(notice)
            }
        }
    }

    // MARK: - Pane activity

    /// Undo restores the original child. Restore its exit marker as soon as
    /// the layout arrives, even if the next remote poll is still seconds away.
    func restorePane(_ pane: PaneID) {
        if let deadline = closedExits.removeValue(forKey: pane), deadline > now() {
            observedExits.insert(pane)
        }
    }

    /// A newly created pane starts at zero. An existing pane may have rung
    /// before we attached, so only subsequent changes count there.
    func notePaneActivity(
        pane: PaneID,
        isNewPane: Bool = false,
        bellCount: UInt64?,
        exit: PaneProgramInfo.ExitStatus?,
        isForeground: Bool
    ) {
        if let bellCount {
            let previous = bellCounts.updateValue(bellCount, forKey: pane) ?? (isNewPane ? 0 : nil)
            if let previous, bellCount > previous, !isForeground {
                pending[.needsAttention, default: []].insert(pane)
                fire(.needsAttention, pane: pane, title: "A background pane")
                refreshBadge()
            }
        }
        guard let exit, observedExits.insert(pane).inserted else { return }
        if exit.failed {
            samples[pane] = nil
            pending[.working]?.remove(pane)
            pending[.done]?.remove(pane)
            pending[.failed, default: []].insert(pane)
            let reason = exit.kind == .signal
                ? "was terminated by signal \(exit.code)."
                : "exited with status \(exit.code)."
            // Foreground facts describe a process group, not necessarily the child.
            fire(.failed, pane: pane, title: "The pane’s child process", failureReason: reason)
            refreshBadge()
        } else {
            finish(pane: pane, at: now())
        }
    }

    /// One poll answer for one pane. A nil progress is a pane that no longer
    /// reports activity. Repeated answers for the same state do nothing, so a
    /// half-second poll never repeats a sound or a banner.
    public func noteProgress(
        pane: PaneID,
        title: String,
        progress: WorkspacePaneProgress?,
        at date: Date? = nil
    ) {
        let at = date ?? now()
        titles[pane] = title
        guard let progress else {
            finish(pane: pane, at: at)
            return
        }
        let state: ActivityState = progress.state == .error ? .failed : .working
        guard var sample = samples[pane] else {
            samples[pane] = Sample(started: at, state: state)
            if state == .working {
                pending[.working, default: []].insert(pane)
            } else {
                pending[.failed, default: []].insert(pane)
            }
            fire(state, pane: pane, title: title)
            refreshBadge()
            return
        }
        if sample.state != state {
            sample.state = state
            samples[pane] = sample
            if state == .working {
                pending[.working, default: []].insert(pane)
            } else {
                pending[.working, default: []].remove(pane)
                pending[.failed, default: []].insert(pane)
            }
            fire(state, pane: pane, title: title)
        } else if state == .working {
            // A viewed badge comes back while the program still works.
            pending[.working, default: []].insert(pane)
        } else {
            pending[.failed, default: []].insert(pane)
        }
        refreshBadge()
    }

    /// A pane's program stopped reporting progress. A working sample that
    /// lasted the threshold becomes Done; a failed sample stays failed.
    private func finish(pane: PaneID, at date: Date) {
        defer { refreshBadge() }
        guard let sample = samples.removeValue(forKey: pane) else {
            pending[.working, default: []].remove(pane)
            return
        }
        pending[.working, default: []].remove(pane)
        guard sample.state == .working else { return }
        guard date.timeIntervalSince(sample.started) >= Self.doneThreshold else { return }
        pending[.done, default: []].insert(pane)
        fire(.done, pane: pane, title: titles[pane] ?? "")
    }

    /// A pane closed. Its counts leave every state.
    public func forget(_ pane: PaneID) {
        samples[pane] = nil
        titles[pane] = nil
        bellCounts[pane] = nil
        if observedExits.remove(pane) != nil {
            let date = now()
            closedExits = closedExits.filter { $0.value > date }
            closedExits[pane] = date.addingTimeInterval(ClosedItem.graceSeconds)
        }
        for state in pending.keys {
            pending[state]?.remove(pane)
        }
        refreshBadge()
    }

    /// Clear the badge when the user returns to the app.
    public func viewed() {
        pending.removeAll()
        refreshBadge()
    }

    /// The panes counted in `state`, for the checks.
    public func panes(in state: ActivityState) -> Set<PaneID> {
        pending[state] ?? []
    }

    /// The live badge number before it becomes a label.
    public var badgeCount: Int {
        pending.reduce(into: Set<PaneID>()) { panes, entry in
            if ActivityRouting.delivery(for: entry.key, preferences: preferences).contains(.dockBadge) {
                panes.formUnion(entry.value)
            }
        }.count
    }

    // MARK: - Delivery

    private func fire(_ state: ActivityState, pane: PaneID, title: String, failureReason: String? = nil) {
        let delivery = ActivityRouting.delivery(for: state, preferences: preferences)
        if delivery.contains(.systemNotification), !isAppActive() {
            deliver?(notice(for: state, pane: pane, title: title, failureReason: failureReason))
        }
        if delivery.contains(.sound) {
            let channels = preferences.channels(for: state)
            _ = playSound?(channels.soundName, preferences.volume)
        }
    }

    private func notice(
        for state: ActivityState,
        pane: PaneID,
        title: String,
        failureReason: String?
    ) -> FinishedNotice {
        let name = title.isEmpty ? "A program" : title
        switch state {
        case .working:
            return FinishedNotice(pane: pane, title: "Working", body: "\(name) reports progress.")
        case .needsAttention:
            return FinishedNotice(pane: pane, title: state.title, body: "\(name) rang the terminal bell.")
        case .failed:
            let reason = failureReason ?? "reported an error."
            return FinishedNotice(pane: pane, title: "Failed", body: "\(name) \(reason)", isFailure: true)
        case .done:
            return FinishedNotice(pane: pane, title: "Done", body: "\(name) finished.")
        }
    }

    private func refreshBadge() {
        let count = badgeCount
        setBadge?(count > 0 ? String(count) : nil)
    }
}
