import SwiftUI

/// Ask daVinci: the Ask settings page. P20.2 fills its groups; the skeleton
/// shows the preview label only.
struct AskPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("Preview") {
                SettingsRowLabel("Ask daVinci", detail: "Preview")
            }
            LiveSettingsGroup(model: model)
        }
    }
}
