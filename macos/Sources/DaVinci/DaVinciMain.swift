import DaVinciKit
import SwiftUI

@main
struct DaVinciMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        DaVinciSettingsScene(delegate: delegate)
    }
}
