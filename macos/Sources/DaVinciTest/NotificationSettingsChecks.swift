import AppKit
@testable import DaVinciKit
import Foundation
import Workspace

/// Checks for the Notifications page: the six toast positions, the activity
/// channel routing, the live centre, and the config keys the page writes.
@MainActor
enum NotificationSettingsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        positionChecks(check)
        routingChecks(check)
        centerChecks(check)
        terminalActivityChecks(check)
        backgroundPaneChecks(check)
        configChecks(check)
        paneChecks(check)
    }

    // MARK: - Toast positions

    private static func positionChecks(_ check: (String, Bool) -> Void) {
        check(
            "notifications: the six toast positions have their own words",
            ToastPosition.allCases.count == 6
                && ToastPosition.topLeading.words == "top left"
                && ToastPosition.bottomTrailing.title == "Bottom right"
        )
        check(
            "notifications: the default position is bottom trailing",
            ToastPosition.bottomTrailing == NotificationPreferences.default.position
        )

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-toast-positions-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = ActivityNotificationCenter.shared.preferences
        defer {
            ActivityNotificationCenter.shared.apply(saved)
            try? FileManager.default.removeItem(at: directory)
        }

        for position in ToastPosition.allCases {
            ActivityNotificationCenter.shared.apply(
                NotificationPreferences(position: position)
            )
            let window = positionWindow()
            let toast = ConnectionToast.showFailure(
                title: "A position check",
                reason: "The toast follows the corner setting.",
                actionTitle: nil,
                in: window,
                cause: .control
            )
            window.contentView?.layoutSubtreeIfNeeded()
            let content = window.contentView
            let frame = toast.visualView.frame
            let bounds = content?.bounds ?? .zero
            let insets = content?.safeAreaInsets ?? NSEdgeInsets()
            let inset = DesignTokens.Space.l
            let horizontal: Bool
            switch position.horizontal {
            case .leading:
                horizontal = abs(frame.minX - (bounds.minX + insets.left + inset)) < 0.5
            case .centre:
                horizontal = abs(frame.midX - bounds.midX) < 0.5
            case .trailing:
                horizontal = abs(frame.maxX - (bounds.maxX - insets.right - inset)) < 0.5
            }
            let vertical: Bool
            if position.isTop {
                vertical = abs(frame.maxY - (bounds.maxY - insets.top - inset)) < 0.5
            } else {
                vertical = abs(frame.minY - (bounds.minY + insets.bottom + inset)) < 0.5
            }
            check(
                "toast position: \(position.rawValue) anchors at its edge",
                horizontal && vertical
            )
            check(
                "toast position: \(position.rawValue) renders offscreen",
                content.map {
                    render($0, to: directory.appendingPathComponent("toast-\(position.rawValue).png"))
                } ?? false
            )
            ConnectionToast.dismiss(cause: .control, in: window)
            window.orderOut(nil)
        }

        // Two toasts stack away from the edge they sit on.
        for position in [ToastPosition.bottomTrailing, .topTrailing] {
            ActivityNotificationCenter.shared.apply(
                NotificationPreferences(position: position)
            )
            let window = positionWindow()
            let first = ConnectionToast.showFailure(
                host: "one.example",
                reason: "Unreachable.",
                in: window,
                retry: {}
            )
            let second = ConnectionToast.showFailure(
                host: "two.example",
                reason: "Unreachable.",
                in: window,
                retry: {}
            )
            window.contentView?.layoutSubtreeIfNeeded()
            let older = first.visualView.frame
            let newer = second.visualView.frame
            let stacked = position.isTop
                ? abs(older.maxY - (newer.minY - DesignTokens.Space.m)) < 0.5
                : abs(older.minY - (newer.maxY + DesignTokens.Space.m)) < 0.5
            check(
                "toast position: two \(position.rawValue) toasts stack away from the edge",
                stacked
            )
            ConnectionToast.dismiss(host: "one.example", in: window)
            ConnectionToast.dismiss(host: "two.example", in: window)
            window.orderOut(nil)
        }

        // The undo toast follows the same six corners.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let undo = UndoToastView()
        undo.install(over: container)
        var undoOK = true
        for position in ToastPosition.allCases {
            let frame = undo.frameForSuperview(bounds: container.bounds, position: position)
            let expectedX: CGFloat
            switch position.horizontal {
            case .leading: expectedX = container.bounds.minX + UndoToastView.horizontalInset
            case .centre: expectedX = container.bounds.midX - frame.width / 2
            case .trailing: expectedX = container.bounds.maxX - UndoToastView.horizontalInset - frame.width
            }
            let expectedY = position.isTop
                ? container.bounds.maxY - UndoToastView.verticalInset - UndoToastView.height
                : container.bounds.minY + UndoToastView.verticalInset
            undoOK = undoOK
                && abs(frame.minX - expectedX) < 0.5
                && abs(frame.minY - expectedY) < 0.5
                && abs(frame.width - 400) < 0.5
        }
        check("toast position: the undo toast follows all six corners", undoOK)
    }

    // MARK: - Routing

    private static func routingChecks(_ check: (String, Bool) -> Void) {
        var preferences = NotificationPreferences.default
        preferences.systemNotifications = true
        preferences.dockBadge = true
        preferences.sounds = true
        check(
            "notifications: the failed state uses every channel by default",
            ActivityRouting.delivery(for: .failed, preferences: preferences)
                == [.systemNotification, .dockBadge, .sound]
        )
        check(
            "notifications: the done state stays quiet by default",
            ActivityRouting.delivery(for: .done, preferences: preferences)
                == [.systemNotification, .dockBadge]
        )
        check(
            "notifications: a working pane is quiet by default",
            ActivityRouting.delivery(for: .working, preferences: preferences).isEmpty
        )

        preferences.states[.working] = ActivityChannels(
            systemNotification: true,
            dockBadge: true,
            sound: true,
            soundName: "Ping"
        )
        check(
            "notifications: a state switch routes to its channel",
            ActivityRouting.delivery(for: .working, preferences: preferences)
                == [.systemNotification, .dockBadge, .sound]
        )
        preferences.systemNotifications = false
        check(
            "notifications: the master switch gates the state switch",
            ActivityRouting.delivery(for: .working, preferences: preferences)
                == [.dockBadge, .sound]
        )
        preferences.dockBadge = false
        preferences.sounds = false
        check(
            "notifications: every master switch gates its channel",
            ActivityRouting.delivery(for: .working, preferences: preferences).isEmpty
        )

        let joined = ActivityChannels(
            systemNotification: true,
            dockBadge: true,
            sound: true
        ).summary
        check(
            "notifications: a state summary joins its channel names",
            joined.localizedCaseInsensitiveContains("Notifications")
                && joined.localizedCaseInsensitiveContains("Dock Badge")
                && joined.localizedCaseInsensitiveContains("Sound")
                && ActivityChannels().summary == "None"
        )

        let sounds = SystemSoundCatalog.names()
        check(
            "notifications: the sound list comes from the system and covers the default",
            sounds.contains(SystemSoundCatalog.defaultName) && sounds.count >= 1
        )
    }

    // MARK: - The live centre

    private static func terminalActivityChecks(_ check: (String, Bool) -> Void) {
        var preferences = NotificationPreferences.default
        preferences.setChannels(
            ActivityChannels(systemNotification: true, dockBadge: true, sound: true),
            for: .needsAttention
        )
        var notices: [FinishedNotice] = []
        var sounds = 0
        let center = ActivityNotificationCenter(
            preferences: preferences,
            deliver: { notices.append($0) },
            playSound: { _, _ in
                sounds += 1
                return true
            }
        )
        var pane = PaneID(UUID())
        func poll(_ result: [String: Any], foreground: Bool = false) {
            let sample = PaneProgramInfo(result: result)
            center.notePaneActivity(
                pane: pane,
                bellCount: sample.bellCount,
                exit: sample.exit,
                isForeground: foreground
            )
        }

        poll(["bell_count": 3])
        poll(["bell_count": 4], foreground: true)
        poll(["bell_count": 4])
        poll(["bell_count": true, "exit": ["kind": "exit", "code": true]])
        check("notifications: baseline, foreground and malformed activity stay quiet", notices.isEmpty && sounds == 0)

        poll(["bell_count": 6])
        poll(["bell_count": 6])
        check(
            "notifications: background bells coalesce and route attention once",
            notices.map(\.title) == ["Needs attention"] && sounds == 1
                && center.panes(in: .needsAttention) == [pane] && center.badgeCount == 1
        )

        let failure: [String: Any] = ["bell_count": 6, "exit": ["kind": "exit", "code": 7]]
        poll(failure)
        poll(failure)
        check(
            "notifications: a failed child exit routes once and reports the actual status",
            notices.map(\.title) == ["Needs attention", "Failed"] && sounds == 2
                && notices.last?.body == "The pane’s child process exited with status 7."
                && center.panes(in: .failed) == [pane] && center.badgeCount == 1
        )
        center.viewed()
        poll(failure)
        check("notifications: viewing clears badges without replaying the exit", center.badgeCount == 0 && sounds == 2)

        let closedAt = Date(timeIntervalSince1970: 100)
        center.now = { closedAt }
        center.forget(pane)
        center.now = { closedAt.addingTimeInterval(ClosedItem.graceSeconds - 1) }
        center.restorePane(pane)
        center.now = { closedAt.addingTimeInterval(ClosedItem.graceSeconds + 10) }
        poll(failure)
        check(
            "notifications: undoing a close does not replay a child exit",
            notices.count == 2 && sounds == 2 && center.badgeCount == 0
        )

        pane = PaneID(UUID())
        poll(["exit": ["kind": "exit", "code": 0]])
        check("notifications: a clean exit without progress does not report failure", notices.count == 2)
        center.forget(pane)
        center.now = { closedAt.addingTimeInterval(2 * ClosedItem.graceSeconds + 10) }
        center.restorePane(pane)
        poll(["exit": ["kind": "signal", "code": 15]])
        check(
            "notifications: after undo expires a signaled child reports failure",
            notices.last?.body == "The pane’s child process was terminated by signal 15."
        )
    }

    private static func backgroundPaneChecks(_ check: (String, Bool) -> Void) {
        guard let daemon = try? TemporaryDaemon(initialPaneInfo: #"{"bell_count":1,"name":"vim"}"#),
              let session = try? TerminalWindowSession(socketPath: daemon.path)
        else {
            check("notifications: background pane fixture starts", false)
            return
        }
        defer { daemon.stop() }
        let center = ActivityNotificationCenter.shared
        let preferences = center.preferences
        let delivery = center.deliver
        let sound = center.playSound
        let badge = center.setBadge
        let active = center.isAppActive
        var notices: [FinishedNotice] = []
        center.apply(.default)
        center.deliver = { notices.append($0) }
        center.playSound = nil
        center.setBadge = nil
        center.isAppActive = { false }
        defer {
            for paneID in daemon.panes {
                if let uuid = DaemonIdentifier.uuid(fromHex: paneID) {
                    center.forget(PaneID(uuid))
                }
            }
            center.deliver = delivery
            center.playSound = sound
            center.setBadge = badge
            center.isAppActive = active
            center.apply(preferences)
        }

        func waitFor(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition(), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            return condition()
        }

        session.start()
        guard waitFor({ session.isReady }), let background = session.selectedPaneID,
              waitFor({ daemon.paneInfoPollCount(for: background) >= 1 })
        else {
            check("notifications: first pane opens", false)
            return
        }
        session.newTab()
        guard waitFor({ session.tabCount == 2 && session.selectedPaneID != background }),
              let second = session.selectedPaneID
        else {
            check("notifications: second tab opens", false)
            return
        }
        session.selectTab(at: 0)
        check(
            "notifications: a new window and background tab count bells before their first poll",
            waitFor { notices.count == 2 } && notices.map(\.title) == ["Needs attention", "Needs attention"]
        )
        notices.removeAll()
        session.selectTab(at: 1)
        daemon.setPaneInfo(#"{"bell_count":2,"exit":{"kind":"exit","code":7}}"#, for: background)
        check(
            "notifications: a background tab receives bell and exit via pane.info",
            waitFor { notices.map(\.title) == ["Needs attention", "Failed"] }
        )
        check(
            "notifications: a child exit is not attributed to the last foreground program",
            notices.last?.body == "The pane’s child process exited with status 7."
        )
        let polls = daemon.paneInfoPollCount(for: background)
        check(
            "notifications: the next background poll does not replay either notification",
            waitFor { daemon.paneInfoPollCount(for: background) >= polls + 2 } && notices.count == 2
        )

        let (gate, firstCount) = daemon.pauseNextPaneInfo(for: background)
        guard waitFor({ daemon.paneInfoPollCount(for: background) > firstCount }) else {
            gate.signal()
            check("notifications: a background poll starts", false)
            return
        }
        let secondCount = daemon.paneInfoPollCount(for: second)
        session.newTab()
        gate.signal()
        check(
            "notifications: queued tab creation runs between pane polls",
            waitFor { session.tabCount == 3 }
                && daemon.pollsBeforeLastTabCreation(for: second) == secondCount
                && waitFor { daemon.paneInfoPollCount(for: second) > secondCount }
        )
    }

    private static func centerChecks(_ check: (String, Bool) -> Void) {
        var preferences = NotificationPreferences.default
        preferences.states[.working] = ActivityChannels(
            systemNotification: true,
            dockBadge: true,
            sound: true,
            soundName: "Ping"
        )
        let base = Date(timeIntervalSince1970: 1_000)
        var notices: [FinishedNotice] = []
        var sounds: [(String, Int)] = []
        var badges: [String?] = []
        let center = ActivityNotificationCenter(
            preferences: preferences,
            deliver: { notices.append($0) },
            playSound: { name, volume in
                sounds.append((name, volume))
                return true
            },
            setBadge: { badges.append($0) },
            isAppActive: { false },
            now: { base }
        )
        let pane = PaneID()
        let progress = WorkspacePaneProgress(state: .indeterminate)

        center.noteProgress(pane: pane, title: "build", progress: progress, at: base)
        check(
            "notifications: a working pane posts one notice, one sound and a badge",
            notices.count == 1
                && notices.first?.title == "Working"
                && sounds.count == 1
                && sounds.first?.0 == "Ping"
                && sounds.first?.1 == preferences.volume
                && (badges.last ?? nil) == "1"
        )
        center.noteProgress(
            pane: pane,
            title: "build",
            progress: progress,
            at: base.addingTimeInterval(1)
        )
        check(
            "notifications: a repeated poll does not repeat an alert",
            notices.count == 1 && sounds.count == 1
        )
        center.noteProgress(
            pane: pane,
            title: "build",
            progress: nil,
            at: base.addingTimeInterval(2)
        )
        check(
            "notifications: a short report clearing is not Done",
            center.panes(in: .done).isEmpty && notices.count == 1
        )

        center.noteProgress(
            pane: pane,
            title: "build",
            progress: progress,
            at: base.addingTimeInterval(10)
        )
        center.noteProgress(
            pane: pane,
            title: "build",
            progress: nil,
            at: base.addingTimeInterval(25)
        )
        check(
            "notifications: a long report clearing becomes Done and badged",
            center.panes(in: .done) == [pane]
                && notices.last?.title == "Done"
                && (badges.last ?? nil) == "1"
        )

        let failing = PaneID()
        center.noteProgress(
            pane: failing,
            title: "tests",
            progress: WorkspacePaneProgress(state: .error),
            at: base.addingTimeInterval(30)
        )
        check(
            "notifications: an error report is Failed and sounds",
            center.panes(in: .failed) == [failing]
                && notices.last?.title == "Failed"
                && sounds.count == 3
                && (badges.last ?? nil) == "2"
        )

        center.viewed()
        check(
            "notifications: viewing the app clears the Dock badge",
            center.badgeCount == 0 && (badges.last ?? nil) == nil
        )

        center.noteProgress(
            pane: pane,
            title: "build",
            progress: progress,
            at: base.addingTimeInterval(40)
        )
        check(
            "notifications: a still-working pane is counted again after viewing",
            center.badgeCount == 1
        )
        center.forget(pane)
        check(
            "notifications: closing a pane removes it from the count",
            center.badgeCount == 0
        )

        // A focused app gets no system banner; the badge and sound still work.
        notices.removeAll()
        let focused = ActivityNotificationCenter(
            preferences: preferences,
            deliver: { notices.append($0) },
            playSound: { _, _ in true },
            setBadge: { _ in },
            isAppActive: { true },
            now: { base }
        )
        focused.noteProgress(pane: pane, title: "build", progress: progress, at: base)
        check("notifications: a focused app posts no system banner", notices.isEmpty)

        var quiet = preferences
        quiet.systemNotifications = false
        quiet.dockBadge = false
        quiet.sounds = false
        var playedSilently = false
        var badgedSilently = false
        let silent = ActivityNotificationCenter(
            preferences: quiet,
            deliver: { notices.append($0) },
            playSound: { _, _ in
                playedSilently = true
                return true
            },
            setBadge: { label in
                badgedSilently = label != nil
            },
            isAppActive: { false },
            now: { base }
        )
        silent.noteProgress(pane: pane, title: "build", progress: progress, at: base)
        check(
            "notifications: all master switches off leave every channel silent",
            silent.badgeCount == 0 && !playedSilently && !badgedSilently
        )
    }

    // MARK: - Config

    private static func configChecks(_ check: (String, Bool) -> Void) {
        let text = """
        notifications.position = "top-centre"
        notifications.system = false
        notifications.badge = false
        notifications.sound = false
        notifications.volume = 35
        notifications.working.system = true
        notifications.working.badge = true
        notifications.attention.sound = true
        notifications.done.sound = true
        notifications.done.soundName = "Ping"
        """
        if let config = try? ConfigLoader.parse(Data(text.utf8)) {
            check(
                "notifications config: every key lands in its field",
                config.notifications.position == .top
                    && config.notifications.systemNotifications == false
                    && config.notifications.dockBadge == false
                    && config.notifications.sounds == false
                    && config.notifications.volume == 35
                    && config.notifications.channels(for: .working).systemNotification
                    && config.notifications.channels(for: .working).dockBadge
                    && config.notifications.channels(for: .needsAttention).sound
                    && config.notifications.channels(for: .done).sound
                    && config.notifications.channels(for: .done).soundName == "Ping"
            )
        } else {
            check("notifications config: every key lands in its field", false)
        }

        check(
            "notifications config: an unknown position is rejected with its line",
            parseError("notifications.position = \"middle\"")?.line == 1
        )
        check(
            "notifications config: a volume outside 0 through 100 is rejected",
            parseError("notifications.volume = 101") != nil
                && parseError("notifications.volume = -1") != nil
        )
        check(
            "notifications config: an unknown state is rejected",
            parseError("notifications.blocked.system = true") != nil
        )

        let defaults = AppConfig.default.notifications
        check(
            "notifications config: the defaults are the measured behaviour",
            defaults.position == .bottomTrailing
                && defaults.systemNotifications
                && defaults.dockBadge
                && defaults.sounds
                && defaults.volume == 70
                && defaults.channels(for: .failed).systemNotification
                && !defaults.channels(for: .done).sound
        )
        var clamped = NotificationPreferences.default
        clamped.setVolume(140)
        check("notifications config: the volume clamps to 0 through 100", clamped.volume == 100)
    }

    private static func paneChecks(_ check: (String, Bool) -> Void) {
        let controls = SettingsView.controls(in: "notifications")
        check(
            "notifications settings: the pane owns its five controls",
            controls == [
                "notificationPosition", "notificationSystem", "notificationBadge",
                "notificationSounds", "notificationVolume",
            ]
        )
        check(
            "notifications settings: search finds the toast and volume rows",
            SettingsView.matches("toast", section: "notifications")
                && SettingsView.matches("volume", section: "notifications")
                && SettingsView.matches("working", section: "notifications")
                && !SettingsView.matches("bluetooth", section: "notifications")
        )
    }

    // MARK: - Helpers

    private static func positionWindow() -> NSWindow {
        let window = AppWindow.make(version: "test")
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        return window
    }

    private static func render(_ view: NSView, to url: URL) -> Bool {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: Int(bounds.width * 2),
                  pixelsHigh: Int(bounds.height * 2),
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              )
        else { return false }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil && data.count > 1000
    }

    private static func parseError(_ text: String) -> ConfigError? {
        do {
            _ = try ConfigLoader.parse(Data(text.utf8))
            return nil
        } catch let error as ConfigError {
            return error
        } catch {
            return nil
        }
    }
}
