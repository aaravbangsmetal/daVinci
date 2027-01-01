import AppKit
import SwiftUI
import Workspace

struct NavigationSession: Identifiable, Equatable {
    let id: String
    let name: String
    let panes: [Program]

    struct Program: Identifiable, Equatable {
        let id: String
        let name: String
        let executable: String?

        var directory: String? = nil

        var isShell: Bool {
            ["zsh", "bash", "fish", "sh", "nu"].contains(name.lowercased())
        }

        var symbol: String {
            switch name.lowercased() {
            case _ where isShell: "terminal.fill"
            case "vim", "nvim", "nano", "emacs": "square.and.pencil"
            case "ssh", "mosh": "network"
            case "git", "lazygit": "arrow.triangle.branch"
            case "codex", "claude", "gemini": "sparkles"
            case "python", "python3", "node", "swift", "zig": "chevron.left.forwardslash.chevron.right"
            case "top", "htop", "btop": "waveform.path.ecg"
            default: "terminal"
            }
        }
    }
}

@MainActor
final class WorkspaceNavigation: NSVisualEffectView {
    struct State: Equatable {
        var placement: TabPlacement = .hidden
        var sessions: [NavigationSession] = []
        var selected: String?
        var focused: String?
        var clearance: CGFloat = 0
        var headerHeight: CGFloat = DesignTokens.Height.paneHeader
        var hosts: [MachineHost] = []
    }

    enum Action {
        case select(String), focus(String), create, commands, hosts, connect(MachineHost), zoom
    }

    private let host = NSHostingView(rootView: NavigationControls(state: State(), send: { _ in }))
    private var displayed = State()
    var send: (Action) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        material = DesignTokens.Glass.sidebarMaterial
        blendingMode = .behindWindow
        // The full-size window already reserves room for the traffic lights.
        // Applying the title bar safe area again pushes this row into the panes.
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ next: State) {
        guard next != displayed else { return }
        displayed = next
        host.rootView = NavigationControls(state: next) { [weak self] in self?.send($0) }
    }

    static func headerHeight(in bounds: NSRect, buttons: NSRect?) -> CGFloat {
        guard let buttons, bounds.intersects(buttons) else { return DesignTokens.Height.paneHeader }
        return max(DesignTokens.Height.paneHeader, (bounds.maxY - buttons.midY) * 2)
    }

    func arrange(
        in bounds: NSRect, placement: TabPlacement, buttons: NSRect? = nil
    ) -> NSRect {
        isHidden = placement == .hidden
        guard !isHidden else { return bounds }
        let side = placement.isSidebar
        let edge: CGRectEdge = switch placement {
        case .sidebar: .minXEdge
        case .right: .maxXEdge
        case .top: .maxYEdge
        case .bottom, .hidden: .minYEdge
        }
        var size = side ? DesignTokens.Size.settingsSidebar : DesignTokens.Height.paneHeader
        if placement == .top { size = Self.headerHeight(in: bounds, buttons: buttons) }
        let parts = bounds.divided(atDistance: size, from: edge)
        autoresizingMask = side ? [.height, placement == .right ? .minXMargin : .maxXMargin]
            : [.width, placement == .top ? .minYMargin : .maxYMargin]
        frame = parts.slice
        host.frame = self.bounds
        return parts.remainder
    }
}

private struct NavigationControls: View {
    let state: WorkspaceNavigation.State
    let send: (WorkspaceNavigation.Action) -> Void

    private var current: NavigationSession? {
        state.sessions.first { $0.id == state.selected }
    }

    var body: some View {
        Group {
            if state.placement.isSidebar {
                sidebar
            } else if state.placement != .hidden {
                toolbar
            }
        }
        .font(Font(DesignTokens.Font.body))
        .lineLimit(1)
        .buttonStyle(.plain)
    }

    private var sidebar: some View {
        VStack(spacing: DesignTokens.Space.xs) {
            HStack(spacing: DesignTokens.Space.m) {
                Spacer()
                actions
            }
            .padding(.horizontal, DesignTokens.Space.l)
            .frame(height: state.headerHeight)
            List {
                Section("Sessions") {
                    ForEach(state.sessions) { session in
                        let selected = session.id == state.selected
                        Button { send(.select(session.id)) } label: {
                            row(session.name, symbol: selected ? "folder.fill" : "folder")
                                .font(Font(selected ? DesignTokens.Font.headline : DesignTokens.Font.body))
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        if selected {
                            ForEach(session.panes) { pane in
                                paneButton(pane)
                                    .padding(.leading, DesignTokens.Space.l)
                            }
                        }
                    }
                    Button { send(.create) } label: { row("New Session", symbol: "plus") }
                }
                Section("Remote Hosts") {
                    ForEach(state.hosts, id: \.self) { host in
                        Button { send(.connect(host)) } label: {
                            row(host.displayName, symbol: "desktopcomputer")
                        }
                        .help(host.rawValue)
                    }
                    Button { send(.hosts) } label: { row("Manage Hosts", symbol: "network") }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider()
            Button { send(.commands) } label: {
                row("Command Palette", symbol: "command")
            }
            .padding(.horizontal, DesignTokens.Space.xl)
            .padding(.bottom, DesignTokens.Space.m)
        }
    }

    private func row(_ title: String, symbol: String) -> some View {
        HStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol)
                .frame(width: DesignTokens.Icon.sidebar)
                .accessibilityHidden(true)
            Text(verbatim: title)
        }
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var toolbar: some View {
        HStack(spacing: DesignTokens.Space.m) {
            Menu {
                ForEach(state.sessions) { session in
                    Button { send(.select(session.id)) } label: {
                        Label(session.name, systemImage: session.id == state.selected ? "checkmark" : "folder")
                    }
                }
                Divider()
                Button("Remote Hosts") { send(.hosts) }
                Button("New Session") { send(.create) }
            } label: {
                Label(current?.name ?? "Sessions", systemImage: "folder")
                    .font(Font(DesignTokens.Font.headline))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: DesignTokens.Size.settingsSidebar, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .help("Sessions")
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: DesignTokens.Space.xs) {
                        ForEach(current?.panes ?? []) { pane in
                            paneButton(pane).frame(width: DesignTokens.Size.settingsSidebar)
                        }
                    }
                    .frame(height: DesignTokens.Height.paneHeader)
                }
                .scrollIndicators(.hidden)
                .onChange(of: state.focused, initial: true) {
                    if let id = state.focused { proxy.scrollTo(id) }
                }
            }
            actions
        }
        .padding(.leading, state.clearance)
        .padding(.horizontal, DesignTokens.Space.l)
    }

    @ViewBuilder
    private var actions: some View {
        if (current?.panes.count ?? 0) > 1 {
            action("Toggle Pane Zoom", symbol: "arrow.up.left.and.arrow.down.right", action: .zoom)
        }
        if !state.placement.isSidebar {
            action("Command Palette", symbol: "command", action: .commands)
        }
        action("New Session", symbol: "plus", action: .create)
    }

    private func action(_ name: String, symbol: String, action: WorkspaceNavigation.Action) -> some View {
        Button { send(action) } label: {
            Image(systemName: symbol)
                .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Color.primary)
        .accessibilityLabel(name)
        .help(name)
    }

    private func paneButton(_ pane: NavigationSession.Program) -> some View {
        let focused = state.focused == pane.id
        return Button { send(.focus(pane.id)) } label: {
            HStack(spacing: DesignTokens.Space.s) {
                ProgramImage(program: pane)
                    .accessibilityHidden(true)
                Text(verbatim: pane.name)
                    .font(Font(DesignTokens.Font.paneTitle))
                    .layoutPriority(1)
                if let directory = pane.directory {
                    Text(verbatim: directory)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, DesignTokens.Space.m)
            .frame(
                maxWidth: .infinity,
                minHeight: state.placement.isSidebar ? DesignTokens.Height.row : DesignTokens.Height.settingsRow,
                alignment: .leading
            )
            .contentShape(Rectangle())
            .modifier(PaneSelection(focused: focused))
        }
        .help([pane.name, pane.directory].compactMap { $0 }.joined(separator: " "))
        .accessibilityAddTraits(focused ? .isSelected : [])
    }
}

private struct PaneSelection: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), focused {
            content.glassEffect(.regular)
        } else {
            content.foregroundStyle(focused ? Color.accentColor : Color.primary)
        }
    }
}

private struct ProgramImage: View {
    let program: NavigationSession.Program
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: program.symbol)
            }
        }
        .frame(width: DesignTokens.Icon.sidebar, height: DesignTokens.Icon.sidebar)
        .task(id: IconKey(executable: program.executable, shell: program.isShell)) {
            icon = nil
            let result = await ProgramIconCache.navigationIcon(
                forExecutable: program.executable, shell: program.isShell
            )
            if !Task.isCancelled { icon = result }
        }
    }

    private struct IconKey: Equatable {
        let executable: String?
        let shell: Bool
    }
}
