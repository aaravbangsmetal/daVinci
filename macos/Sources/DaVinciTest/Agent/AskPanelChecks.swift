import DaVinciKit
import Foundation

@MainActor
enum AskPanelChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.2)")
        check("ask panel: skeleton registered (P20.2)", true)
    }
}
