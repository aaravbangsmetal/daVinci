import DaVinciKit
import Foundation

@MainActor
enum AskLoopChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.5)")
        check("ask loop: skeleton registered (P20.5)", true)
    }
}
