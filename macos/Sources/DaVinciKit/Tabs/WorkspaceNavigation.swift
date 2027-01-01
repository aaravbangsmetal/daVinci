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
        var processName: String? = nil

        var badge: ProgramBadge {
            ProgramBadge.resolve(name: name, executable: executable, processName: processName)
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
        var remote: MachineHost?
        var connections: [MachineHost: MachineConnectionState] = [:]

        var machineName: String { remote?.rawValue ?? "This Mac" }
        var machineSymbol: String { remote == nil ? "laptopcomputer" : "network" }
        var connectionLabel: String {
            guard let remote else { return "Local" }
            return "SSH · " + (connections[remote]?.label ?? remote.displayName)
        }
    }

    enum Action {
        case select(String), focus(String), create, commands, hosts, connect(MachineHost), addHost, local
    }

    private let host = NSHostingView(rootView: NavigationControls(state: State(), send: { _ in }))
    private var displayed = State()
    var send: (Action) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        material = DesignTokens.Glass.windowSurfaceMaterial
        state = .active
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: DesignTokens.Surface.window).opacity(DesignTokens.Surface.windowBaseAlpha))
        .font(Font(DesignTokens.Font.body))
        .lineLimit(1)
        .buttonStyle(.plain)
    }

    private var sidebar: some View {
        VStack(spacing: DesignTokens.Space.xs) {
            HStack(spacing: DesignTokens.Space.xs) {
                Spacer()
                actions
            }
            .padding(.horizontal, DesignTokens.Space.m)
            .padding(.leading, state.clearance)
            .frame(height: state.headerHeight)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DesignTokens.Space.xs) {
                        row(state.machineName, symbol: state.machineSymbol)
                            .font(Font(DesignTokens.Font.headline))
                            .help(state.connectionLabel)
                        ForEach(state.sessions) { session in
                            Button { send(.select(session.id)) } label: {
                                Text(verbatim: session.name)
                                    .font(Font(DesignTokens.Font.callout))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, DesignTokens.Space.m)
                                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl,
                                           alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(session.id == state.selected ? .isSelected : [])
                            ForEach(session.panes) { pane in
                                paneButton(pane)
                            }
                        }
                        if state.remote != nil {
                            Button { send(.local) } label: {
                                row("This Mac", symbol: "laptopcomputer")
                            }
                        }
                        ForEach(state.hosts, id: \.self) { host in
                            hostButton(host)
                        }
                    }
                    .padding(.horizontal, DesignTokens.Space.m)
                }
                .onChange(of: state.focused, initial: true) {
                    if let id = state.focused { proxy.scrollTo(id) }
                }
            }
            HStack(spacing: DesignTokens.Space.xs) {
                Button { send(.hosts) } label: {
                    row(state.connectionLabel, symbol: state.machineSymbol)
                        .font(Font(DesignTokens.Font.callout))
                }
                .help("Manage Remote Hosts")
                action("Add Remote Host", symbol: "globe", action: .addHost)
            }
            .padding(.horizontal, DesignTokens.Space.m)
            .padding(.bottom, DesignTokens.Space.m)
        }
    }

    private func hostButton(_ host: MachineHost) -> some View {
        let status = state.connections[host]
        let failed = status.map { !$0.acceptsInput && !$0.isReconnecting } ?? false
        return Button { send(.connect(host)) } label: {
            HStack(spacing: DesignTokens.Space.xs) {
                row(host.rawValue, symbol: failed ? "exclamationmark.circle" : "network")
                if failed {
                    Text("Retry").font(Font(DesignTokens.Font.callout)).foregroundStyle(.secondary)
                } else if status?.isReconnecting == true {
                    ProgressView().controlSize(.small)
                } else if status?.acceptsInput == true {
                    Image(systemName: "checkmark.circle")
                }
            }
            .frame(minHeight: DesignTokens.Height.row)
            .contentShape(Rectangle())
        }
        .help(status?.label ?? "Connect via SSH")
    }

    private func row(_ title: String, symbol: String) -> some View {
        HStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol)
                .frame(width: DesignTokens.Icon.sidebar)
                .accessibilityHidden(true)
            Text(verbatim: title)
        }
        .padding(.horizontal, DesignTokens.Space.m)
        .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var toolbar: some View {
        HStack(spacing: DesignTokens.Space.m) {
            Menu {
                Section(state.machineName) {
                    ForEach(state.sessions) { session in
                        Button { send(.select(session.id)) } label: {
                            if session.id == state.selected {
                                Label(session.name, systemImage: "checkmark")
                            } else {
                                Text(verbatim: session.name)
                            }
                        }
                    }
                }
                if state.remote != nil { Button("This Mac") { send(.local) } }
                ForEach(state.hosts, id: \.self) { host in
                    Button { send(.connect(host)) } label: {
                        Label(host.rawValue, systemImage: "network")
                    }
                }
                Divider()
                Button("New Session") { send(.create) }
                Button("Add Remote Host…") { send(.addHost) }
                Button("Manage Remote Hosts…") { send(.hosts) }
            } label: {
                Label(current?.name ?? "Sessions", systemImage: state.machineSymbol)
                    .font(Font(DesignTokens.Font.headline))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .help(state.machineName + " · " + state.connectionLabel)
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
        action("Command Palette", symbol: "command", action: .commands)
        action("New Session", symbol: "plus", action: .create)
    }

    private func action(_ name: String, symbol: String, action: WorkspaceNavigation.Action) -> some View {
        NavigationButton(name: name, symbol: symbol) { send(action) }
            .frame(width: DesignTokens.Height.row, height: DesignTokens.Height.row)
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
                Image(systemName: NSImage(systemSymbolName: program.badge.symbol, accessibilityDescription: nil) == nil
                    ? "terminal" : program.badge.symbol)
            }
        }
        .frame(width: DesignTokens.Icon.sidebar, height: DesignTokens.Icon.sidebar)
        .task(id: IconKey(executable: program.executable, bundleID: program.badge.bundleID)) {
            icon = nil
            let result = await ProgramIconCache.navigationIcon(
                forExecutable: program.executable, bundleID: program.badge.bundleID
            )
            if !Task.isCancelled { icon = result }
        }
    }

    private struct IconKey: Equatable {
        let executable: String?
        let bundleID: String?
    }
}


/// AppKit tracks hover, press, drag-out cancellation and keyboard activation.
private struct NavigationButton: NSViewRepresentable {
    let name: String
    let symbol: String
    let activate: () -> Void

    final class Coordinator: NSObject {
        var activate: () -> Void
        init(_ activate: @escaping () -> Void) { self.activate = activate }
        @objc func press() { activate() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(activate) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.press))
        button.bezelStyle = .recessed
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.setButtonType(.momentaryPushIn)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.activate = activate
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        button.toolTip = name
        button.setAccessibilityLabel(name)
    }
}
