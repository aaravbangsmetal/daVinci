import SwiftUI

/// Agents: the agent setup settings page. P19.7 fills its groups; the
/// skeleton shows the preview label only.
struct AgentsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            SettingsSection("Preview") {
                SettingsRowLabel("Agents", detail: "Preview")
            }
        }
    }
}
