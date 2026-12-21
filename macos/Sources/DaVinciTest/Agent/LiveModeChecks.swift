import DaVinciKit
import Foundation

@MainActor
enum LiveModeChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.6)")
        check("live mode: skeleton registered (P20.6)", true)
    }
}
