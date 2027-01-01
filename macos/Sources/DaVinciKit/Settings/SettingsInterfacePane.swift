import AppKit
import SwiftUI

/// Interface: the appearance tiles, the pane surface and spacing, the header
/// behaviour and window restoration. Every row reads and writes a config key
/// the app applies live, and Appearance lives here exactly once.
struct InterfacePane: View {
    @ObservedObject var model: SettingsModel
    var query = ""
    @State private var lastLayout: TabPlacement = .top

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .interface)
    }

    private var showsAppearance: Bool { filter.shows(.appearance) }
    private var showsTint: Bool { filter.shows(.tintWithTheme) }
    private var showsMaterial: Bool { filter.shows(.paneMaterial) }
    private var showsSpacing: Bool { filter.shows(.paneSpacing) }
    private var showsDim: Bool { filter.shows(.dimInactivePanes) }
    private var showsDimAmount: Bool { filter.shows(.paneDimAmount) }
    private var showsHeader: Bool { filter.shows(.paneHeaderControls) }
    private var showsRestore: Bool { filter.shows(.restoreWindowFrames) }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { model.appearance },
            set: { model.appearance = $0; model.commitAppearance() }
        )
    }

    private var materialBinding: Binding<PaneMaterial> {
        Binding(
            get: { model.paneMaterial },
            set: { model.paneMaterial = $0; model.commitPaneMaterial() }
        )
    }

    private var spacingBinding: Binding<PaneSpacing> {
        Binding(
            get: { model.paneSpacing },
            set: { model.paneSpacing = $0; model.commitPaneSpacing() }
        )
    }

    private var headerControlsBinding: Binding<PaneHeaderControls> {
        Binding(
            get: { model.paneHeaderControls },
            set: { model.paneHeaderControls = $0; model.commitPaneHeaderControls() }
        )
    }

    var body: some View {
        SettingsForm(model: model) {
            if showsAppearance || showsTint || showsMaterial {
                SettingsSection("Appearance") {
                    if showsAppearance || showsMaterial {
                        tileGroups
                    }
                    if showsTint {
                        SettingsToggle(
                            model: model,
                            flag: .tintWithTheme,
                            title: "Tint with theme"
                        )
                    }
                } footer: {
                    if reduceTransparency && showsMaterial {
                        SettingsFooterNote(
                            "Reduce Transparency is on in System Settings, so panes use Paper.",
                            icon: "info.circle"
                        )
                    } else {
                        SettingsFooterNote(
                            "Glass panes blend the theme background with the desktop.",
                            icon: "info.circle"
                        )
                    }
                }
            }

            if filter.shows(.tabPlacement) {
                SettingsSection("Toolbar") {
                    SettingsControlRow(title: "Toolbar layout") {
                        SettingsIconSegmented(
                            selection: Binding(
                                get: { model.tabPlacement },
                                set: { model.tabPlacement = $0; model.commitTabPlacement() }
                            ),
                            options: [
                                .init(value: .top, title: "Above", symbol: "rectangle.topthird.inset.filled"),
                                .init(value: .sidebar, title: "Left", symbol: "sidebar.left"),
                                .init(value: .right, title: "Right", symbol: "sidebar.right"),
                                .init(value: .bottom, title: "Below", symbol: "rectangle.bottomthird.inset.filled")
                            ]
                        )
                        .fixedSize()
                        .padding(.vertical, -DesignTokens.Settings.Segmented.rowCompensation)
                        .accessibilityLabel("Toolbar layout")
                    }
                    SettingsControlRow(title: "Show toolbar") {
                        Toggle("Show toolbar", isOn: Binding(
                            get: { model.tabPlacement != .hidden },
                            set: { visible in
                                if !visible { lastLayout = model.tabPlacement }
                                model.tabPlacement = visible ? lastLayout : .hidden
                                model.commitTabPlacement()
                            }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                }
            }

            if showsSpacing || showsDim || showsDimAmount || showsHeader {
                SettingsSection("Panes") {
                    if showsSpacing {
                        SettingsControlRow(title: "Pane spacing") {
                            SettingsIconSegmented(
                                selection: spacingBinding,
                                options: [
                                    .init(
                                        value: .comfortable,
                                        title: "Comfortable",
                                        symbol: "square.grid.2x2"
                                    ),
                                    .init(
                                        value: .compact,
                                        title: "Compact",
                                        symbol: "rectangle.split.2x2"
                                    ),
                                ]
                            )
                            .fixedSize()
                            // The large picker is 28 pt tall; the negative
                            // inset keeps its row at the measured one-line
                            // height and lets the track use the row padding.
                            .padding(.vertical, -DesignTokens.Settings.Segmented.rowCompensation)
                        }
                    }
                    if showsDim {
                        SettingsToggle(
                            model: model,
                            flag: .paneDimInactive,
                            title: "Dim inactive panes",
                            detail: "Quiet the panes that are not taking input while more than one is open."
                        )
                    }
                    if showsHeader {
                        SettingsControlRow(
                            title: "Pane header controls",
                            detail: "Show the split, close and more buttons on the focused pane and on hover, or on every pane."
                        ) {
                            Picker("Pane header controls", selection: headerControlsBinding) {
                                Text("Focused or hover").tag(PaneHeaderControls.focused)
                                Text("Always").tag(PaneHeaderControls.always)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    if showsDimAmount {
                        SettingsNavigationRow(
                            "Customize panes",
                            detail: "Adjust how far an unfocused pane recedes."
                        ) {
                            CustomizePanesPage(model: model)
                        }
                    }
                }
            }

            if showsRestore {
                SettingsSection("Window") {
                    SettingsToggleRow(
                        isOn: Binding(
                            get: { model.restoreWindowFrames },
                            set: { model.restoreWindowFrames = $0; model.commitRestoreWindowFrames() }
                        ),
                        title: "Restore window size and position",
                        detail: "Sessions always survive in the background; this only remembers where windows were."
                    )
                }
            }

            if filter.filtersControls,
               !showsAppearance, !showsTint, !showsMaterial, !showsSpacing,
               !showsDim, !showsDimAmount, !showsHeader, !showsRestore
            {
                SettingsNoMatches(query: query)
            }
        }
    }

    /// The two tile groups, each a native picker, separated by the measured
    /// vertical divider. Reduce Transparency keeps the material group visible
    /// but disabled, because the app draws Paper either way.
    @ViewBuilder private var tileGroups: some View {
        HStack(alignment: .top, spacing: DesignTokens.Settings.pickerGroupGap) {
            if showsAppearance {
                SettingsTilePicker(
                    selection: appearanceBinding,
                    groups: [
                        .init(title: "Color scheme", options: appearanceOptions),
                    ]
                )
            }
            if showsAppearance && showsMaterial {
                Divider()
                    .frame(height: dividerHeight)
            }
            if showsMaterial {
                SettingsTilePicker(
                    selection: materialBinding,
                    groups: [
                        .init(title: "Pane style", options: materialOptions),
                    ]
                )
                .disabled(reduceTransparency)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }

    private var dividerHeight: CGFloat {
        DesignTokens.Settings.pickerTileHeight
            + DesignTokens.Settings.pickerCaptionGap
            + DesignTokens.Height.row
            + DesignTokens.Settings.pickerLabelGap
    }

    private var appearanceOptions: [SettingsTilePicker<AppearanceMode>.Option] {
        [
            .init(
                value: .system,
                title: AppearanceMode.system.settingsTitle,
                preview: AnyView(InterfaceTileArt(kind: .auto))
            ),
            .init(
                value: .light,
                title: AppearanceMode.light.settingsTitle,
                preview: AnyView(InterfaceTileArt(kind: .light))
            ),
            .init(
                value: .dark,
                title: AppearanceMode.dark.settingsTitle,
                preview: AnyView(InterfaceTileArt(kind: .dark))
            ),
        ]
    }

    private var materialOptions: [SettingsTilePicker<PaneMaterial>.Option] {
        [
            .init(
                value: .paper,
                title: "Paper",
                preview: AnyView(InterfaceTileArt(kind: .paper))
            ),
            .init(
                value: .glass,
                title: "Glass",
                preview: AnyView(InterfaceTileArt(kind: .glass))
            ),
        ]
    }
}

/// The pushed sub-page: the one dimming strength that has a real token behind
/// it. It saves on release, so a drag writes one line rather than one per step.
private struct CustomizePanesPage: View {
    @ObservedObject var model: SettingsModel

    private var dimBinding: Binding<Double> {
        Binding(
            get: { model.paneDimAmount },
            set: { model.paneDimAmount = $0 }
        )
    }

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("Inactive Panes") {
                SettingsControlRow(
                    title: "Dim amount",
                    detail: "How far a pane without keyboard focus recedes. Zero keeps it at full brightness."
                ) {
                    HStack(spacing: DesignTokens.Space.m) {
                        Slider(
                            value: dimBinding,
                            in: AppConfig.paneDimAmountRange
                        ) { editing in
                            if !editing { model.commitPaneDimAmount() }
                        }
                        .frame(width: DesignTokens.SettingsInterface.dimSliderWidth)
                        Text("\(Int((model.paneDimAmount * 100).rounded())) %")
                            .font(.body)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(
                                width: DesignTokens.SettingsInterface.dimValueWidth,
                                alignment: .trailing
                            )
                    }
                }
            }
        }
        .onDisappear { model.commitPaneDimAmount() }
    }
}

/// The material a pane actually draws: Reduce Transparency always uses Paper,
/// even while Glass stays selected in the file.
public enum PaneMaterialAvailability {
    public static func effective(
        _ material: PaneMaterial,
        reduceTransparency: Bool
    ) -> PaneMaterial {
        reduceTransparency ? .paper : material
    }

    public static func isEnabled(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }
}
