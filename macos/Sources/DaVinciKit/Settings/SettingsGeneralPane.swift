import AppKit
import ServiceManagement
import SwiftUI

/// General: the live update state with the real check, and the two launch
/// preferences. Every control reads live state: the update controller, the
/// system's login item or a `config.toml` key.
struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    @StateObject private var updates = UpdateStatusModel()
    @StateObject private var login = GeneralLoginItemModel()

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .general)
    }

    private var showsSummary: Bool {
        filter.showsRow(["version", "update", "check", "summary", "about", "install"])
    }

    private var showsChannel: Bool {
        filter.shows(.updateChannel)
    }

    private var showsLaunch: Bool {
        filter.shows(.showWindowOnLaunch)
            || filter.showsRow(["login", "startup", "launch", "open at login"])
    }

    private var updateChannelBinding: Binding<UpdateChannel> {
        Binding(
            get: { model.updateChannel },
            set: {
                model.updateChannel = $0
                model.commitUpdateChannel()
                updates.setChannel($0)
            }
        )
    }

    var body: some View {
        SettingsForm(model: model) {
            if showsSummary || showsChannel {
                Section {
                    if showsSummary {
                        GeneralUpdateStatusRow(updates: updates)
                    }
                    if showsChannel {
                        SettingsControlRow(
                            title: "Update channel",
                            detail: "Choose stable releases or opt-in beta builds from the signed feed."
                        ) {
                            Picker("Update channel", selection: updateChannelBinding) {
                                ForEach(UpdateChannel.allCases, id: \.self) { channel in
                                    Text(channel.settingsTitle).tag(channel)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                        }
                        .disabled(updates.isBusy)
                    }
                }
            }

            if showsLaunch {
                SettingsSection("Launch") {
                    SettingsToggle(
                        model: model,
                        flag: .showWindowOnLaunch,
                        title: "Show window on launch",
                        detail: "When off, sessions keep running and the Dock icon opens a window."
                    )
                    GeneralLoginItemToggle(login: login)
                    if login.needsApproval {
                        SettingsControlRow(
                            title: "Approval needed",
                            detail: "Allow daVinci in System Settings to finish turning this on."
                        ) {
                            Button("Open Login Items Settings\u{2026}") {
                                GeneralLoginItemModel.openSystemSettings()
                            }
                        }
                    }
                }
            }

            if filter.filtersControls, !showsSummary, !showsChannel, !showsLaunch {
                SettingsNoMatches(query: query)
            }
        }
        .task {
            updates.setChannel(model.updateChannel)
            updates.refreshLastChecked()
            login.refresh()
        }
        .onChange(of: model.updateChannel) { _, next in
            updates.setChannel(next)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            updates.refreshLastChecked()
            login.refresh()
        }
    }
}

/// The update card's one row: the app icon with its state badge, the live
/// title and last-checked line, and the check or install button.
private struct GeneralUpdateStatusRow: View {
    @ObservedObject var updates: UpdateStatusModel

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            icon
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(updates.title)
                    .font(Font(DesignTokens.Font.headline))
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(updates.subtitle(now: context.date))
                        .font(Font(DesignTokens.Font.caption1))
                        .foregroundStyle(Color(nsColor: DesignTokens.Text.secondary))
                }
            }
            Spacer(minLength: DesignTokens.Space.l)
            if updates.isChecking {
                ProgressView()
                    .controlSize(.small)
            } else if let action = updates.actionTitle {
                Button(action) {
                    updates.performAction()
                }
                .buttonBorderShape(.capsule)
                .disabled(!updates.canUseAction)
            }
        }
        .padding(.vertical, DesignTokens.Space.xs)
        .settingsRowChrome()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(updates.title). \(updates.subtitle())")
    }

    private var icon: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(
                    width: DesignTokens.SettingsGeneral.appIcon,
                    height: DesignTokens.SettingsGeneral.appIcon
                )
                .accessibilityHidden(true)
            badge
        }
    }

    @ViewBuilder private var badge: some View {
        switch updates.badge {
        case .none, .checking:
            EmptyView()
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .font(Font(DesignTokens.SettingsGeneral.badgeFont))
                .foregroundStyle(Color(nsColor: DesignTokens.Color.settingsStatusConnected))
                .accessibilityHidden(true)
        case .available:
            Image(systemName: "arrow.down.circle.fill")
                .font(Font(DesignTokens.SettingsGeneral.badgeFont))
                .foregroundStyle(Color(nsColor: DesignTokens.Color.settingsTileBlue))
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Font(DesignTokens.SettingsGeneral.badgeFont))
                .foregroundStyle(Color(nsColor: DesignTokens.Color.settingsStatusConnecting))
                .accessibilityHidden(true)
        }
    }
}

/// The system switch for the launch-at-login registration. It reflects the
/// real `SMAppService.mainApp` state and reads it again when the app becomes
/// active, so a change made in System Settings shows up here.
private struct GeneralLoginItemToggle: View {
    @ObservedObject var login: GeneralLoginItemModel

    var body: some View {
        SettingsToggleRow(
            isOn: Binding(
                get: { login.isOn },
                set: { login.setEnabled($0) }
            ),
            title: "Open at login",
            detail: login.statusText
        )
        .disabled(login.isApplying)
    }
}

public enum GeneralLoginItemStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case notFound
    case unknown
}

/// The launchd operations the login row needs. Tests use a scripted service,
/// so no test registers or removes a real login item.
public protocol GeneralLoginItemService: AnyObject, Sendable {
    func status() -> GeneralLoginItemStatus
    func register() throws
    func unregister() throws
}

public final class SMAppServiceGeneralLoginItem: GeneralLoginItemService, @unchecked Sendable {
    private let service = SMAppService.mainApp

    public init() {}

    public func status() -> GeneralLoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .unknown
        }
    }

    public func register() throws {
        try service.register()
    }

    public func unregister() throws {
        try service.unregister()
    }
}

/// The login item's live state. Queries and registration run on one serial
/// background queue, because launchd can take a moment and the main thread
/// must never wait for it.
@MainActor
public final class GeneralLoginItemModel: ObservableObject {
    @Published public private(set) var status: GeneralLoginItemStatus = .unknown
    @Published public private(set) var error: String?
    @Published public private(set) var isApplying = false

    private let service: any GeneralLoginItemService
    private let queue = DispatchQueue(label: "davinci.settings.login-item")

    public init(service: any GeneralLoginItemService = SMAppServiceGeneralLoginItem()) {
        self.service = service
    }

    /// Registered but waiting for the user's approval still reads as on, so
    /// turning it off removes the registration.
    public var isOn: Bool {
        status == .enabled || status == .requiresApproval
    }

    public var needsApproval: Bool {
        status == .requiresApproval
    }

    public var statusText: String {
        if let error { return error }
        switch status {
        case .enabled:
            return "daVinci opens when you log in to this Mac."
        case .requiresApproval:
            return "macOS needs your approval in Login Items."
        case .notRegistered:
            return "daVinci does not open when you log in."
        case .notFound:
            return "macOS did not find daVinci's login item."
        case .unknown:
            return "The login item state is unavailable."
        }
    }

    public func refresh() {
        guard !isApplying else { return }
        read()
    }

    public func setEnabled(_ enabled: Bool) {
        guard !isApplying else { return }
        isApplying = true
        error = nil
        let service = self.service
        queue.async { [weak self] in
            var failure: String?
            do {
                if enabled {
                    try service.register()
                } else {
                    try service.unregister()
                }
            } catch {
                failure = "macOS could not change the login item."
            }
            let status = service.status()
            DispatchQueue.main.async {
                guard let self else { return }
                self.status = status
                self.error = failure
                self.isApplying = false
            }
        }
    }

    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func read() {
        let service = self.service
        queue.async { [weak self] in
            let status = service.status()
            DispatchQueue.main.async {
                self?.status = status
            }
        }
    }
}
