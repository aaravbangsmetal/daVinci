import AppKit
import SwiftUI

/// One activity state's own page: its three channels and its alert sound.
/// Every switch writes the state's `notifications.<name>.*` keys through the
/// same settings model as the rest of the window, so a change applies live.
struct SettingsActivityStatePage: View {
    @ObservedObject var model: SettingsModel
    let state: ActivityState

    @State private var sounds = SystemSoundCatalog.names()
    private let player = SystemSoundPlayer()

    private var channels: ActivityChannels {
        model.notifications.channels(for: state)
    }

    private var availableSounds: [String] {
        sounds.contains(channels.soundName)
            ? sounds
            : [channels.soundName] + sounds
    }

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection(state.title, subtitle: state.detail) {
                SettingsToggleRow(
                    isOn: binding(.systemNotification),
                    title: "Show a notification",
                    detail: "Only while daVinci is not the active app."
                )

                SettingsToggleRow(
                    isOn: binding(.dockBadge),
                    title: "Badge the Dock icon",
                    detail: "Counts the panes in this state until you return to daVinci."
                )

                SettingsToggleRow(
                    isOn: binding(.sound),
                    title: "Play a sound",
                    detail: "At the volume set on the Notifications page."
                )

                SettingsControlRow(
                    title: "Sound",
                    detail: "Choosing a sound previews it."
                ) {
                    Picker("Sound", selection: soundBinding) {
                        ForEach(availableSounds, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            } footer: {
                SettingsFooterNote(
                    footerText,
                    icon: "info.circle"
                )
            }
        }
    }

    private var footerText: String {
        switch state {
        case .working:
            "A program shows this state while it reports OSC 9;4 progress in a foreground pane."
        case .needsAttention:
            "A pane rings the terminal bell while you are looking elsewhere."
        case .failed:
            "A program reports a progress error, or the pane’s child exits with a nonzero status or is terminated by a signal."
        case .done:
            "A program shows this state when its progress report clears after at least \(Int(ActivityNotificationCenter.doneThreshold)) seconds."
        }
    }

    private func binding(_ channel: ActivityChannel) -> Binding<Bool> {
        Binding(
            get: { model.notifications.channels(for: state).enabled(channel) },
            set: { enabled in
                var next = model.notifications.channels(for: state)
                next.set(channel, to: enabled)
                model.notifications.setChannels(next, for: state)
                model.commitNotifications()
            }
        )
    }

    private var soundBinding: Binding<String> {
        Binding(
            get: { model.notifications.channels(for: state).soundName },
            set: { name in
                var next = model.notifications.channels(for: state)
                next.soundName = name
                model.notifications.setChannels(next, for: state)
                model.commitNotifications()
                _ = player.play(name, volume: model.notifications.volume)
            }
        )
    }
}
