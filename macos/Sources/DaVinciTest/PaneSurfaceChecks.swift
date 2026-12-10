import AppKit
@testable import DaVinciKit
@testable import Workspace

/// The pane surfaces keep one tone when the window is inactive. Only AppKit's
/// own window chrome dims, so every material behind the cards is pinned active.
@MainActor
enum PaneSurfaceChecks {
    static func run(_ check: (String, Bool) -> Void) {
        let saved = WorkspaceChrome.current
        defer {
            WorkspaceChrome.current = saved
            GlassSurface.forcesFallback = false
        }
        WorkspaceChrome.current = .fallback

        let cardSurface = WorkspaceChrome.current.makePaneSurface(
            NSView(),
            DesignTokens.Radius.pane,
            DesignTokens.Surface.pane
        )
        if let effect = cardSurface.view as? NSVisualEffectView {
            check(
                "pane fallback surface keeps the active look",
                effect.state == .active && effect.blendingMode == .behindWindow
            )
        } else {
            check("pane fallback surface is a visual effect view", false)
        }

        GlassSurface.forcesFallback = true
        let glass = GlassSurface.makePane(
            content: NSView(),
            cornerRadius: DesignTokens.Radius.pane,
            tint: DesignTokens.Surface.pane
        )
        if let effect = glass.view as? NSVisualEffectView {
            check(
                "pane fallback material keeps the active look",
                effect.state == .active && effect.material == DesignTokens.Glass.paneFallbackMaterial
            )
        } else {
            check("pane fallback material is a visual effect view", false)
        }

        let workspace = SplitWorkspaceView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 400),
            splitLayout: SplitLayout(pane: .random())
        )
        check(
            "window base keeps the active look",
            workspace.windowBaseStateForCheck == .active
        )
    }
}
