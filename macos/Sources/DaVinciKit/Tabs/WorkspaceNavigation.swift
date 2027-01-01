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

        var symbol: String {
            switch name.lowercased() {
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
        var hosts: [MachineHost] = []
    }

    enum Action {
        case select(String), focus(String), create, commands, hosts, connect(MachineHost)
    }

    private let host = NSHostingView(rootView: NavigationControls(state: State(), send: { _ in }))
    private var displayed = State()
    var send: (Action) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        material = DesignTokens.Glass.sidebarMaterial
        blendingMode = .behindWindow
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

    func arrange(in bounds: NSRect, placement: TabPlacement) -> NSRect {
        isHidden = placement == .hidden
        guard !isHidden else { return bounds }
        let side = placement == .sidebar
        let edge: CGRectEdge = side ? .minXEdge : (placement == .top ? .maxYEdge : .minYEdge)
        let size = side ? DesignTokens.Size.settingsSidebar : DesignTokens.Height.paneHeader
        let parts = bounds.divided(atDistance: size, from: edge)
        autoresizingMask = side ? [.height, .maxXMargin]
            : [.width, placement == .top ? .minYMargin : .maxYMargin]
        frame = parts.slice
        host.frame = self.bounds
        return parts.remainder
    }
}

private struct NavigationControls: View {
    let state: WorkspaceNavigation.State
    let send: (WorkspaceNavigation.Action) -> Void

    var body: some View {
        if state.placement == .sidebar {
            List {
                Button { send(.commands) } label: { Label("Command Palette", systemImage: "command") }

                Section("Sessions") {
                    ForEach(state.sessions) { session in
                        sessionButton(session)
                        if session.id == state.selected {
                            ForEach(session.panes) { pane in
                                Button { send(.focus(pane.id)) } label: {
                                    Label {
                                        Text(verbatim: pane.name).lineLimit(1)
                                    } icon: {
                                        ProgramImage(program: pane).id(pane.executable)
                                    }
                                    .padding(.leading, DesignTokens.Space.xl)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .foregroundStyle(state.focused == pane.id ? Color.accentColor : .primary)
                                .accessibilityAddTraits(state.focused == pane.id ? .isSelected : [])
                            }
                        }
                    }
                    create
                }
                Section("Remote Hosts") {
                    ForEach(state.hosts, id: \.self) { host in
                        Button { send(.connect(host)) } label: {
                            Label {
                                Text(verbatim: host.displayName).lineLimit(1)
                            } icon: {
                                Image(systemName: "desktopcomputer")
                            }
                        }
                        .help(host.rawValue)
                    }
                    Button { send(.hosts) } label: { Label("Manage Hosts", systemImage: "network") }
                }
            }
            .listStyle(.sidebar)
            .labelStyle(NavigationLabelStyle())
            .scrollContentBackground(.hidden)
            .buttonStyle(.plain)
            .padding(.top, DesignTokens.Height.paneHeader)
        } else {
            HStack {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(state.sessions) { session in sessionButton(session) }
                        }
                    }
                    .onChange(of: state.selected, initial: true) {
                        if let id = state.selected { proxy.scrollTo(id) }
                    }
                }
                create.labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .padding(.leading, state.clearance)
            .padding(.horizontal, DesignTokens.Space.l)
        }
    }

    private var create: some View {
        Button { send(.create) } label: { Label("New Session", systemImage: "plus") }
            .help("New Session")
    }

    private func sessionButton(_ session: NavigationSession) -> some View {
        let selected = session.id == state.selected
        return Button { send(.select(session.id)) } label: {
            Label {
                Text(verbatim: session.name).lineLimit(1)
            } icon: {
                Image(systemName: selected ? "rectangle.stack.fill" : "rectangle.stack")
            }
            .fontWeight(selected ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(selected ? Color.accentColor : .primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NavigationLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: DesignTokens.Space.m) {
            configuration.icon
                .foregroundStyle(Color.primary)
                .frame(width: DesignTokens.Icon.sidebar)
            configuration.title
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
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
        .task(id: program.executable) {
            icon = ProgramIconCache.icon(forExecutable: program.executable) {
                icon = ProgramIconCache.iconIfCached(forExecutable: program.executable)
            }
        }
    }
}
