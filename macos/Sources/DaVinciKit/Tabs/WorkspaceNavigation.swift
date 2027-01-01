import AppKit
import SwiftUI
import Workspace

private let localMachineSymbol = "macbook.gen2"

struct NavigationSession: Identifiable, Equatable {
    let id: String
    let name: String
    var tabs: [Tab]

    struct Tab: Identifiable, Equatable {
        let id: String
        let panes: [Program]
        let focused: String?

        var front: Program? { panes.first { $0.id == focused } ?? panes.first }
        var stack: [Program] {
            guard let front else { return [] }
            return [front] + panes.lazy.filter { $0.id != front.id }.prefix(2)
        }
    }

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
        var selectedTab: String?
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
        case toggleSidebar, close(String), placement(TabPlacement), newTab(String), select(String), activate(String), focus(String), create, commands, hosts, connect(MachineHost), addHost, local
    }

    static func restoreButton(_ action: @escaping () -> Void) -> NSView {
        let button = NSHostingView(rootView: NavigationAction(
            name: "Show Sidebar", symbol: "sidebar.left", activate: action
        ))
        button.safeAreaRegions = []
        button.sizingOptions = []
        return button
    }

    private let host = NSHostingView(rootView: NavigationControls(state: State(), send: { _ in }))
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
        host.rootView = NavigationControls(state: next) { [weak self] in self?.send($0) }
    }

    static func headerHeight(in bounds: NSRect, buttons: NSRect?) -> CGFloat {
        guard let buttons, bounds.intersects(buttons) else { return DesignTokens.Height.paneHeader }
        return max(DesignTokens.Height.paneHeader, (bounds.maxY - buttons.midY) * 2)
    }

    func arrange(
        in bounds: NSRect, placement: TabPlacement, buttons: NSRect? = nil, paneGap: CGFloat = 0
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
        var size = side ? DesignTokens.Size.navigationSidebar : DesignTokens.Height.navigationStrip
        if placement == .top { size = max(size, Self.headerHeight(in: bounds, buttons: buttons)) }
        let parts = bounds.divided(atDistance: size, from: edge)
        autoresizingMask = side ? [.height, placement == .right ? .minXMargin : .maxXMargin]
            : [.width, placement == .top ? .minYMargin : .maxYMargin]
        // Paint through the outer pane gutter. Leaving this strip to the
        // workspace exposes a different material beside the sidebar.
        var surface = parts.slice
        if side {
            let gutter = min(max(0, paneGap), parts.remainder.width)
            surface.size.width += gutter
            if placement == .right { surface.origin.x -= gutter }
        }
        frame = surface
        host.frame = self.bounds
        // The workspace already insets its outer cards. Share that gutter
        // with the strip so both sides of the tabs have the same clearance.
        var area = parts.remainder
        if !side {
            let shared = min(max(0, paneGap), size)
            area.size.height += shared
            if placement == .bottom { area.origin.y -= shared }
        }
        return area
    }
}

private struct NavigationControls: View {
    let state: WorkspaceNavigation.State
    let send: (WorkspaceNavigation.Action) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var current: NavigationSession? {
        state.sessions.first { $0.id == state.selected }
    }

    var body: some View {
        Group {
            if state.placement.isSidebar {
                sidebar
                    .frame(width: DesignTokens.Size.navigationSidebar)
                    .frame(maxWidth: .infinity, alignment: state.placement == .right ? .trailing : .leading)
            } else if state.placement != .hidden {
                toolbar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: DesignTokens.Surface.window).opacity(reduceTransparency ? 1 : DesignTokens.Surface.navigationBaseAlpha))
        .font(Font(DesignTokens.Font.body))
        .lineLimit(1)
        .buttonStyle(.plain)
        .onChange(of: state.placement, initial: true) {
            if state.placement.isSidebar { lastSidebar = state.placement }
            picker = false
            filter = false
            hoveringFilter = false
        }
    }

    @State private var lastSidebar: TabPlacement = .sidebar
    @State private var picker = false
    @State private var filter = false
    @State private var query = ""
    @State private var onlineOnly = false
    @State private var hiddenMachines = Set<MachineHost?>()
    @State private var folded = Set<String>()
    @State private var collapsed = false
    @State private var hoveringFilter = false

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
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !hiddenMachines.contains(state.remote) {
                            NavigationHeader(title: state.machineName, symbol: state.machineSymbol,
                                             collapsed: $collapsed, select: { collapsed.toggle() },
                                             add: { send(.create) })
                                .help(state.connectionLabel)
                            if !collapsed {
                                ForEach(state.sessions) { session in
                                    NavigationHeader(title: session.name, symbol: nil,
                                                     collapsed: membership(session.id, in: $folded),
                                                     select: { selectSession(session.id) },
                                                     add: { reveal(session.id); send(.newTab(session.id)) })
                                        .accessibilityAddTraits(session.id == state.selected ? .isSelected : [])
                                    if !folded.contains(session.id) {
                                        ForEach(session.tabs) { tab in
                                            tabButton(tab)
                                        }
                                    }
                                }
                            }
                        }
                        if state.remote != nil && !hiddenMachines.contains(nil) {
                            Button { send(.local) } label: { row("This Mac", symbol: localMachineSymbol) }
                        }
                        ForEach(state.hosts, id: \.self) { host in
                            if !hiddenMachines.contains(host) && (!onlineOnly || state.connections[host]?.acceptsInput == true) {
                                hostButton(host)
                            }
                        }
                    }
                    .padding(.leading, state.placement == .right ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                    .padding(.trailing, state.placement == .sidebar ? DesignTokens.Space.xs : DesignTokens.Settings.selectionInset)
                }
                .onChange(of: state.selectedTab) {
                    if let selected = state.selected { reveal(selected) }
                }
                .onChange(of: state.selectedTab, initial: true) {
                    if let id = state.selectedTab { proxy.scrollTo(id) }
                }
            }
            HStack(spacing: DesignTokens.Space.xxs) {
                Button { filter.toggle() } label: {
                    HStack(spacing: DesignTokens.Space.s) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        if hoveringFilter || filter || onlineOnly || !hiddenMachines.isEmpty { Text("Filter") }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DesignTokens.Space.m)
                    .frame(height: DesignTokens.Height.settingsRow)
                    .contentShape(Rectangle())
                    .modifier(NavigationHover(active: filter))
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Filter Hosts")
                .onHover { hoveringFilter = $0 }
                .popover(isPresented: $filter, arrowEdge: .top) { filters }
                action("New Session", symbol: "rectangle.stack.badge.plus", action: .create)
                action("Add Remote Host", symbol: "globe", action: .addHost)
            }
            .padding(.horizontal, DesignTokens.Settings.selectionInset)
            .padding(.vertical, DesignTokens.Space.m)
        }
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
        collapsed = false
        folded.remove(id)
        hiddenMachines.remove(state.remote)
    }

    private func membership<T: Hashable>(_ key: T, in values: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(key) }, set: { included in
            if included { values.wrappedValue.insert(key) }
            else { values.wrappedValue.remove(key) }
        })
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach([false, true], id: \.self) { online in
                Button {
                    onlineOnly = online
                    hiddenMachines.removeAll()
                } label: {
                    HStack {
                        row(online ? "Online Hosts" : "All Hosts", symbol: online ? "waveform" : "square.stack.3d.up")
                        if online == onlineOnly && hiddenMachines.isEmpty {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.secondary)
                                .frame(width: DesignTokens.Icon.sidebar)
                                .padding(.trailing, DesignTokens.Space.m)
                        }
                    }
                    .frame(height: DesignTokens.Height.row)
                    .contentShape(Rectangle())
                    .modifier(NavigationHover())
                }
            }
            Divider().padding(.vertical, DesignTokens.Space.xs)
            ScrollView {
                VStack(spacing: 0) {
                    machineToggle(nil)
                    if let remote = state.remote { machineToggle(remote) }
                    ForEach(state.hosts, id: \.self) { machineToggle($0) }
                }
            }
            .frame(height: min(DesignTokens.Size.navigationTab,
                CGFloat(state.hosts.count + (state.remote == nil ? 1 : 2)) * DesignTokens.Height.row))
        }
        .buttonStyle(.plain)
        .padding(GlassModal.contentInset)
        .frame(width: DesignTokens.Size.settingsSidebar)
    }

    private func machineToggle(_ host: MachineHost?) -> some View {
        let hidden = membership(host, in: $hiddenMachines)
        let title = host?.rawValue ?? "This Mac"
        let visible = Binding(get: { !hidden.wrappedValue }, set: { hidden.wrappedValue = !$0 })
        return HStack(spacing: 0) {
            Button { visible.wrappedValue.toggle() } label: {
                row(title, symbol: host == nil ? localMachineSymbol : "globe")
            }
            .accessibilityHidden(true)
            Toggle(title, isOn: visible)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)
                .saturation(0)
                .frame(width: DesignTokens.Icon.sidebar)
                .padding(.trailing, DesignTokens.Space.m)
        }
        .frame(height: DesignTokens.Height.row)
        .modifier(NavigationHover())
    }

    private func hostButton(_ host: MachineHost) -> some View {
        let status = state.connections[host]
        let failed = status.map { !$0.acceptsInput && !$0.isReconnecting } ?? false
        let detail = status?.label ?? "Offline"
        let compact = state.placement.isSidebar
        return Button { choose(.connect(host)) } label: {
            HStack(spacing: DesignTokens.Space.s) {
                Image(systemName: failed ? "exclamationmark.circle" : "globe")
                    .font(Font(DesignTokens.Font.body))
                    .foregroundStyle(failed ? Color.orange : Color.secondary)
                    .frame(width: DesignTokens.Height.paneControl)
                Text(verbatim: host.rawValue)
                    .font(Font(compact ? DesignTokens.Font.callout : DesignTokens.Font.body))
                    .fontWeight(.medium)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if status?.isReconnecting == true { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, DesignTokens.Settings.selectionInset)
            .frame(height: compact ? DesignTokens.Height.settingsRow : DesignTokens.Height.row)
            .contentShape(Rectangle())
            .modifier(NavigationHover())
        }
        .accessibilityValue(detail)
        .help(host.rawValue + " · " + detail + (failed ? " · Retry SSH Connection" : ""))
    }

    private func row(_ title: String, symbol: String?) -> some View {
        HStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol ?? "checkmark")
                .opacity(symbol == nil ? 0 : 1)
                .frame(width: DesignTokens.Icon.sidebar)
                .accessibilityHidden(true)
            Text(verbatim: title)
        }
        .padding(.horizontal, DesignTokens.Space.m)
        .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func choose(_ action: WorkspaceNavigation.Action) {
        picker = false
        send(action)
    }

    private var pickerButton: some View {
        Button { picker.toggle() } label: {
            HStack(spacing: DesignTokens.Space.m) {
                Image(systemName: "rectangle.stack").foregroundStyle(.secondary)
                Text(verbatim: current?.name ?? "Sessions")
                    .font(Font(DesignTokens.Font.paneTitle))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, DesignTokens.Space.m)
            .frame(minHeight: DesignTokens.Height.settingsRow)
            .contentShape(Rectangle())
            .modifier(NavigationHover(active: picker))
        }
        .accessibilityLabel("Sessions")
        .help(state.machineName + " · " + state.connectionLabel)
        .popover(isPresented: $picker, arrowEdge: .bottom) { sessionPicker }
    }

    private var sessionPicker: some View {
        let sessions = state.sessions.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        let hosts = state.hosts.filter { query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query) }
        let rows = sessions.count + hosts.count + (state.remote == nil ? 1 : 2)
        return VStack(spacing: DesignTokens.Space.xs) {
            SessionSearch(text: $query) {
                if let first = sessions.first { choose(.select(first.id)) }
                else if let host = hosts.first { choose(.connect(host)) }
            }
            .frame(height: GlassModal.fieldHeight)
            ScrollView {
                LazyVStack(spacing: 0) {
                    HStack(spacing: 0) {
                        row(state.machineName, symbol: state.machineSymbol).foregroundStyle(.secondary)
                        Button { choose(.create) } label: { Image(systemName: "plus") }.help("New Session")
                    }
                    .frame(height: DesignTokens.Height.row)
                    ForEach(sessions) { session in
                        Button { choose(.select(session.id)) } label: {
                            row(session.name, symbol: session.id == state.selected ? "checkmark" : nil)
                                .frame(height: DesignTokens.Height.row)
                                .modifier(NavigationHover(active: session.id == state.selected))
                        }
                    }
                    if state.remote != nil {
                        Button { choose(.local) } label: { row("This Mac", symbol: localMachineSymbol) }
                    }
                    ForEach(hosts, id: \.self) { hostButton($0) }
                }
            }
            .frame(height: min(DesignTokens.Size.navigationTab * 2,
                               CGFloat(rows) * DesignTokens.Height.row))
            Divider()
            Button { choose(.create) } label: { row("New Session", symbol: "rectangle.stack.badge.plus") }
            Divider()
            Button { choose(.addHost) } label: { row("Add Remote Host…", symbol: "globe") }
            Button { choose(.placement(lastSidebar)) } label: { row("Show Sidebar", symbol: "sidebar.left") }
            Button { choose(.hosts) } label: { row("Manage Hosts…", symbol: "gearshape") }
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .padding(GlassModal.contentInset)
        .frame(width: DesignTokens.Size.settingsSidebar)
        .onDisappear { query = "" }
    }

    private var toolbar: some View {
        HStack(spacing: DesignTokens.Space.m) {
            pickerButton
                .frame(maxWidth: DesignTokens.Settings.searchWidth)
                .fixedSize(horizontal: true, vertical: false)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(current?.tabs ?? []) { tab in
                            tabButton(tab).frame(width: DesignTokens.Size.navigationTab)
                        }
                    }
                    .frame(height: DesignTokens.Height.settingsRow)
                    .background(.quinary, in: Capsule())
                }
                .scrollIndicators(.hidden)
                .onChange(of: state.selectedTab, initial: true) {
                    if let id = state.selectedTab { proxy.scrollTo(id) }
                }
            }
            actions
        }
        .padding(.leading, state.clearance)
        .padding(.horizontal, DesignTokens.Space.l)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: state.placement.isSidebar ? DesignTokens.Space.xxs : DesignTokens.Space.s) {
            action("Command Palette", symbol: "command", action: .commands)
            if let current {
                action("New Tab", symbol: "plus", action: .newTab(current.id))
            } else {
                action("New Session", symbol: "plus", action: .create)
            }
        }
    }

    private func action(_ name: String, symbol: String, action: WorkspaceNavigation.Action) -> some View {
        NavigationAction(name: name, symbol: symbol) { send(action) }
    }

    @ViewBuilder
    private func tabButton(_ tab: NavigationSession.Tab) -> some View {
        if let pane = tab.front {
            NavigationTab(tab: tab, pane: pane, sidebar: state.placement.isSidebar,
                          focused: state.selectedTab == tab.id, send: send)
        }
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

private struct NavigationTab: View {
    let tab: NavigationSession.Tab
    let pane: NavigationSession.Program
    let sidebar: Bool
    let focused: Bool
    let send: (WorkspaceNavigation.Action) -> Void
    @State private var hovered = false

    private func close() { send(.close(tab.id)) }

    var body: some View {
        HStack(spacing: 0) {
            Button { send(.activate(tab.id)) } label: {
                HStack(spacing: DesignTokens.Space.s) {
                    ProgramStack(programs: tab.stack, sidebar: sidebar).accessibilityHidden(true)
                    Text(verbatim: pane.name)
                        .font(Font(DesignTokens.Font.body).weight(.medium))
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
            .accessibilityAction(named: "Close Tab", close)
            if hovered {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(Font(DesignTokens.Font.caption1))
                        .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                        .contentShape(Circle())
                        .modifier(NavigationHover(muted: true))
                }
                .padding(.trailing, DesignTokens.Space.s)
                .help("Close Tab")
                .accessibilityLabel("Close Tab")
            }
        }
        .foregroundStyle(focused ? Color.primary : Color.secondary)
        .contentShape(Rectangle())
        .modifier(PaneSelection(focused: focused))
        .onHover { hovered = $0 }
        .contextMenu {
            if tab.panes.count > 1 {
                ForEach(tab.panes) { program in
                    Button { send(.focus(program.id)) } label: {
                        if program.id == pane.id {
                            Label(program.name, systemImage: "checkmark")
                        } else {
                            Text(verbatim: program.name)
                        }
                    }
                }
                Divider()
            }
            Button("Close Tab", action: close)
        }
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

/// Hover reveals the actions without changing the label tone. Keep the
/// same contrast on press, including in inactive windows.
private struct NavigationHeaderStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.secondary)
    }
}

private struct NavigationHeader: View {
    let title: String
    let symbol: String?
    @Binding var collapsed: Bool
    let select: () -> Void
    let add: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.xs) {
            Button(action: select) {
                HStack(spacing: DesignTokens.Space.s) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(Font(DesignTokens.Font.callout))
                            .frame(width: DesignTokens.Height.paneControl)
                    }
                    Text(verbatim: title)
                        .font(Font(symbol == nil ? DesignTokens.Font.caption1 : DesignTokens.Font.callout))
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity, minHeight: DesignTokens.Height.paneControl, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAction(named: collapsed ? "Expand" : "Collapse") { collapsed.toggle() }
            .accessibilityAction(named: symbol == nil ? "New Tab" : "New Session", add)
            Button(action: add) {
                Image(systemName: symbol == nil ? "plus.circle" : "rectangle.stack.badge.plus")
                    .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                    .contentShape(Circle())
            }
            .accessibilityLabel(symbol == nil ? "New Tab" : "New Session")
            .font(Font(DesignTokens.Font.callout))
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            Button { collapsed.toggle() } label: {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .frame(width: DesignTokens.Height.paneControl, height: DesignTokens.Height.paneControl)
                    .contentShape(Circle())
            }
            .accessibilityLabel((collapsed ? "Expand " : "Collapse ") + title)
            .font(Font(DesignTokens.Font.caption1).weight(.medium))
            .opacity(hovered || collapsed ? 1 : 0)
            .allowsHitTesting(hovered || collapsed)
        }
        .buttonStyle(NavigationHeaderStyle())
        .padding(.leading, DesignTokens.Settings.selectionInset)
        .padding(.trailing, DesignTokens.Space.xs)
        .frame(height: symbol == nil ? DesignTokens.Height.settingsRow : DesignTokens.Height.paneControl)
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

private struct ProgramStack: View {
    let programs: [NavigationSession.Program]
    let sidebar: Bool

    var body: some View {
        let overlap = DesignTokens.Height.paneControl - DesignTokens.Space.xs
        let layout = sidebar
            ? AnyLayout(VStackLayout(spacing: -overlap))
            : AnyLayout(HStackLayout(spacing: -overlap))
        layout {
            ForEach(sidebar ? Array(programs.reversed()) : programs) { program in
                ProgramImage(program: program)
                    .zIndex(-Double(programs.firstIndex(of: program) ?? 0))
            }
        }
        .fixedSize()
    }
}

private struct ProgramImage: View {
    let program: NavigationSession.Program
    @State private var icon: NSImage?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
                    .brightness(scheme == .dark ? DesignTokens.Fill.darkProgramIconLift : 0)
            } else {
                // Give symbols an opaque app tile so a rear icon never shows
                // through the front glyph in a multi-pane tab.
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: DesignTokens.Size.settingsTile, height: DesignTokens.Size.settingsTile)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .overlay {
                        Image(systemName: fallbackSymbol)
                            .font(Font(DesignTokens.Font.callout))
                            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    }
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

    private var fallbackSymbol: String {
        let symbol = program.badge.symbol
        if symbol == "cursorarrow.square.fill" { return "cube.fill" }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? "terminal" : symbol
    }

    private struct IconKey: Equatable {
        let executable: String?
        let bundleID: String?
    }
}

/// Use the palette's actual field so the editor, clear button and fill share
/// its appearance and insets, including when system appearance changes.
private struct SessionSearch: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        let row = GlassModalField(field: BorderlessSearchField(frame: .zero), identifier: "sessions.search")
        var owner: SessionSearch

        init(_ owner: SessionSearch) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            owner.text = row.field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            owner.onSubmit()
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSView {
        let row = context.coordinator.row
        let field = row.field
        field.placeholderString = "Filter sessions…"
        field.setAccessibilityLabel("Filter sessions and hosts")
        field.font = DesignTokens.Font.body
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        DispatchQueue.main.async { [weak field] in
            guard let field else { return }
            field.window?.makeFirstResponder(field)
        }
        return row.container
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        let field = coordinator.row.field
        if field.stringValue != text { field.stringValue = text }
        coordinator.row.updateFillGeometry()
    }
}
