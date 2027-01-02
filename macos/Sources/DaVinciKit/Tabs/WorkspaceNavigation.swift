import AppKit
import SwiftUI
import Workspace

private let localMachineSymbol = "macbook.gen2"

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
        var machineSymbol: String { remote == nil ? localMachineSymbol : "network" }
        var connectionLabel: String {
            guard let remote else { return "Local" }
            return "SSH · " + (connections[remote]?.label ?? remote.displayName)
        }
    }

    enum Action {
        case toggleSidebar, close(String), split(String), select(String), focus(String), create, commands, connect(MachineHost), addHost, local
    }

    static func restoreButton(_ action: @escaping () -> Void) -> NSView {
        let button = NSHostingView(rootView: NavigationAction(
            name: "Show Sidebar", symbol: "sidebar.left", activate: action
        ))
        button.safeAreaRegions = []
        button.sizingOptions = []
        return button
    }

    private let host = NSHostingView(rootView: NavigationControls(
        state: State(), send: { _ in }, openMachineSwitcher: {}
    ))
    private var displayed = State()
    var send: (Action) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        material = .sidebar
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
        host.rootView = NavigationControls(
            state: next,
            send: { [weak self] in self?.send($0) },
            openMachineSwitcher: { [weak self] in self?.presentMachineSwitcher() }
        )
    }

    private func presentMachineSwitcher() {
        guard let window else { return }
        let entries = MachineSwitcherPanel.entries(
            remote: displayed.remote,
            hosts: displayed.hosts,
            connections: displayed.connections
        )
        MachineSwitcherPanel.present(
            from: window,
            placement: displayed.placement,
            entries: entries
        ) { [weak self] choice in
            switch choice {
            case .local: self?.send(.local)
            case .host(let host): self?.send(.connect(host))
            case .addHost: self?.send(.addHost)
            }
        }
    }

    static func headerHeight(in bounds: NSRect, buttons: NSRect?) -> CGFloat {
        guard let buttons, bounds.intersects(buttons) else { return DesignTokens.Height.paneHeader }
        return max(DesignTokens.Height.paneHeader, (bounds.maxY - buttons.midY) * 2)
    }

    func arrange(
        in bounds: NSRect, placement: TabPlacement, paneGap: CGFloat = 0
    ) -> NSRect {
        isHidden = placement == .hidden
        guard !isHidden else { return bounds }
        let edge: CGRectEdge = placement == .right ? .maxXEdge : .minXEdge
        let parts = bounds.divided(atDistance: DesignTokens.Size.navigationSidebar, from: edge)
        autoresizingMask = [.height, placement == .right ? .minXMargin : .maxXMargin]
        // Paint through the outer pane gutter to avoid a material seam.
        var surface = parts.slice
        let gutter = min(max(0, paneGap), parts.remainder.width)
        surface.size.width += gutter
        if placement == .right { surface.origin.x -= gutter }
        frame = surface
        host.frame = self.bounds
        return parts.remainder
    }
}

private struct NavigationControls: View {
    let state: WorkspaceNavigation.State
    let send: (WorkspaceNavigation.Action) -> Void
    let openMachineSwitcher: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Environment(\.colorScheme) private var scheme

    private var navigationOpacity: CGFloat {
        if reduceTransparency { return 1 }
        return scheme == .dark ? DesignTokens.Surface.navigationDarkAlpha : DesignTokens.Surface.navigationBaseAlpha
    }

    private var current: NavigationSession? {
        state.sessions.first { $0.id == state.selected }
    }

    var body: some View {
        Group {
            if state.placement.isSidebar {
                sidebar
                    .frame(width: DesignTokens.Size.navigationSidebar)
                    .frame(maxWidth: .infinity, alignment: state.placement == .right ? .trailing : .leading)

            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color(nsColor: scheme == .dark
                ? DesignTokens.Surface.window
                : DesignTokens.Surface.pane)
                .opacity(navigationOpacity)
        )
        .font(Font(DesignTokens.Font.body))
        .onChange(of: state.remote) { folded.removeAll() }
        .lineLimit(1)
        .buttonStyle(.plain)
    }

    @State private var folded = Set<String>()

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                action("Hide Sidebar", symbol: state.placement == .right ? "sidebar.right" : "sidebar.left",
                       action: .toggleSidebar)
                Spacer(minLength: 0)
                actions
            }
            .padding(.leading, state.clearance)
            .padding(.horizontal, DesignTokens.Space.m)
            .frame(height: state.headerHeight)
            .padding(.bottom, -DesignTokens.Space.xs)
            machineButton
                .padding(.leading, state.placement == .right ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                .padding(.trailing, state.placement == .sidebar ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                .padding(.vertical, DesignTokens.Space.xs)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(state.sessions) { session in
                            SessionHeader(title: session.name,
                                          collapsed: membership(session.id, in: $folded),
                                          select: { selectSession(session.id) },
                                          add: { reveal(session.id); send(.split(session.id)) })
                                .accessibilityAddTraits(session.id == state.selected ? .isSelected : [])
                            if !folded.contains(session.id) {
                                ForEach(session.panes) { pane in
                                    paneButton(pane)
                                        .padding(.leading, DesignTokens.Space.xl)
                                }
                            }
                        }
                    }
                    .padding(.leading, state.placement == .right ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                    .padding(.trailing, state.placement == .sidebar ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                }
                .onChange(of: state.focused) {
                    if let selected = state.selected { reveal(selected) }
                }
                .onChange(of: state.focused, initial: true) {
                    if let id = state.focused { proxy.scrollTo(id) }
                }
            }
        }
    }

    private var machineButton: some View {
        Button(action: openMachineSwitcher) {
            HStack(spacing: DesignTokens.Space.xs) {
                Image(systemName: state.machineSymbol)
                    .font(Font(DesignTokens.Font.body))
                Text(verbatim: state.machineName)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(Font(DesignTokens.Font.caption1).weight(.semibold))
            }
            .padding(.horizontal, DesignTokens.Space.xs)
            .frame(height: DesignTokens.Height.row)
            .contentShape(Capsule())
            .modifier(NavigationHover(muted: true))
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.machineName)
        .accessibilityValue(state.connectionLabel)
        .accessibilityHint("Opens the machine switcher")
    }

    private func selectSession(_ id: String) {
        if id == state.selected && !folded.contains(id) {
            folded.insert(id)
        } else {
            reveal(id)
            send(.select(id))
        }
    }

    private func reveal(_ id: String) {
        folded.remove(id)
    }

    private func membership<T: Hashable>(_ key: T, in values: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(key) }, set: { included in
            if included { values.wrappedValue.insert(key) }
            else { values.wrappedValue.remove(key) }
        })
    }

    private var actions: some View {
        HStack(spacing: DesignTokens.Space.xxs) {
            action("New Session", symbol: "rectangle.stack.badge.plus", action: .create)
            action("Command Palette", symbol: "command", action: .commands)
            if let current {
                action("Split Right", symbol: "plus", action: .split(current.id))
            }
        }
    }

    private func action(_ name: String, symbol: String, action: WorkspaceNavigation.Action) -> some View {
        NavigationAction(name: name, symbol: symbol) { send(action) }
    }

    private func paneButton(_ pane: NavigationSession.Program) -> some View {
        NavigationPane(pane: pane, focused: state.focused == pane.id, send: send)
    }
}

private struct NavigationAction: View {
    let name: String
    let symbol: String
    let activate: () -> Void

    var body: some View {
        Button(action: activate) {
            Image(systemName: symbol)
                .font(Font(DesignTokens.Font.body).weight(.medium))
                .frame(width: DesignTokens.Height.row, height: DesignTokens.Height.row)
                .contentShape(Circle())
                .modifier(NavigationHover(muted: true))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct NavigationPane: View {
    let pane: NavigationSession.Program
    let focused: Bool
    let send: (WorkspaceNavigation.Action) -> Void
    @State private var hovered = false

    private func close() { send(.close(pane.id)) }

    var body: some View {
        HStack(spacing: 0) {
            Button { send(.focus(pane.id)) } label: {
                HStack(spacing: DesignTokens.Space.m) {
                    ProgramImage(program: pane).accessibilityHidden(true)
                    Text(verbatim: pane.name)
                        .font(Font(DesignTokens.Font.body))
                        .layoutPriority(1)
                    if let directory = pane.directory {
                        Text(verbatim: directory)
                            .foregroundStyle(.secondary)
                            .truncationMode(.middle)
                    }
                }
                .padding(.leading, DesignTokens.Settings.selectionInset)
                .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.settingsRow, alignment: .leading)
                .contentShape(Rectangle())
            }
            .help([pane.name, pane.directory].compactMap { $0 }.joined(separator: " "))
            .accessibilityAddTraits(focused ? .isSelected : [])
            .accessibilityAction(named: "Close Pane", close)
            if hovered {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(Font(DesignTokens.Font.caption1))
                        .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                        .contentShape(Circle())
                        .modifier(NavigationHover(muted: true))
                }
                .padding(.trailing, DesignTokens.Space.s)
                .help("Close Pane")
                .accessibilityLabel("Close Pane")
            }
        }
        .foregroundStyle(focused ? Color(nsColor: .labelColor) : Color.secondary)
        .contentShape(Rectangle())
        .modifier(PaneSelection(focused: focused))
        .onHover { hovered = $0 }
        .contextMenu { Button("Close Pane", action: close) }
    }
}

private struct NavigationHover: ViewModifier {
    var active = false
    var muted = false
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let strong = contrast == .increased
        let fill = active || strong ? DesignTokens.Fill.selected : DesignTokens.Fill.hover
        let fade = scheme == .dark && !strong && !hovered ? DesignTokens.Fill.headerControlRestBlend : 0
        content
            .foregroundStyle(muted ? AnyShapeStyle(Color.secondary.opacity(1 - fade)) : AnyShapeStyle(.foreground))
            .background(hovered || active ? Color(nsColor: fill) : .clear, in: Capsule())
            .onHover { hovered = $0 }
    }
}

private struct SessionHeader: View {
    let title: String
    @Binding var collapsed: Bool
    let select: () -> Void
    let add: () -> Void
    @State private var hovered = false
    var body: some View {
        HStack(spacing: DesignTokens.Space.xs) {
            Button { collapsed.toggle() } label: {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(Font(DesignTokens.Font.caption1).weight(.medium))
                    .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                    .contentShape(Circle())
                    .modifier(NavigationHover(muted: true))
            }
            .accessibilityLabel((collapsed ? "Expand " : "Collapse ") + title)
            Button(action: select) {
                Text(verbatim: title)
                    .font(Font(DesignTokens.Font.caption1))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityAction(named: "Split Right", add)
            Button(action: add) {
                Image(systemName: "plus.circle")
                    .font(Font(DesignTokens.Font.callout))
                    .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                    .contentShape(Circle())
                    .modifier(NavigationHover(muted: true))
            }
            .accessibilityLabel("Split Right")
            .help("Split Right")
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
        .padding(.trailing, DesignTokens.Space.xs)
        .frame(height: DesignTokens.Height.settingsRow)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct PaneSelection: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), focused {
            content.glassEffect(.regular)
        } else {
            content.modifier(NavigationHover(active: focused))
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
        .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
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
