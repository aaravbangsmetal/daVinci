import DaVinciKit
import Foundation

@MainActor
enum CompanionChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.5)")
        check("companion: skeleton registered (P21.5)", true)
    }
}
