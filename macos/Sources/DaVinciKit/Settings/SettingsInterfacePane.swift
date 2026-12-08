import AppKit
import SwiftUI

/// Interface: the pane surface, focus and header behaviour, and window
/// restoration. Every row reads and writes a config key the app applies live.
struct InterfacePane: View {
    @ObservedObject var model: SettingsModel
    var query = ""

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var filter: SettingsSearchFilter {
        SettingsSearchFilter(query: query, pane: .interface)
    }

    private var showsMaterial: Bool { filter.shows(.paneMaterial) }
    private var showsDim: Bool { filter.shows(.dimInactivePanes) }
    private var showsHeader: Bool { filter.shows(.paneHeaderControls) }
    private var showsRestore: Bool { filter.shows(.restoreWindowFrames) }

    private var materialBinding: Binding<PaneMaterial> {
        Binding(
            get: { model.paneMaterial },
            set: { model.paneMaterial = $0; model.commitPaneMaterial() }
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
            if showsMaterial || showsDim || showsHeader {
                Section {
                    if showsMaterial {
                        SettingsControlRow(
                            title: "Pane material",
                            detail: reduceTransparency
                                ? "Paper is in use while Reduce Transparency is on."
                                : "Glass lets the window material show through the paper."
                        ) {
                            Picker("Pane material", selection: materialBinding) {
                                Text("Glass").tag(PaneMaterial.glass)
                                Text("Paper").tag(PaneMaterial.paper)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .disabled(reduceTransparency)
                            .fixedSize()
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
                } footer: {
                    if reduceTransparency && showsMaterial {
                        SettingsFooterNote(
                            "Reduce Transparency is on in System Settings, so panes use Paper."
                        )
                    }
                }
            }

            if showsRestore {
                Section("Window") {
                    Toggle(isOn: Binding(
                        get: { model.restoreWindowFrames },
                        set: { model.restoreWindowFrames = $0; model.commitRestoreWindowFrames() }
                    )) {
                        SettingsRowLabel(
                            "Restore window size and position",
                            detail: "Sessions always survive in the background; this only remembers where windows were."
                        )
                    }
                    .toggleStyle(.switch)
                }
            }

            if filter.filtersControls, !showsMaterial, !showsDim, !showsHeader, !showsRestore {
                SettingsNoMatches(query: query)
            }
        }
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
