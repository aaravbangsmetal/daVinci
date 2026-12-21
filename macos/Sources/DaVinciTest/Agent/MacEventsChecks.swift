import DaVinciKit
import Foundation

@MainActor
enum MacEventsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.3)")
        check("mac events: skeleton registered (P21.3)", true)
    }
}
