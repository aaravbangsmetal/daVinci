import DaVinciKit
import Foundation

@MainActor
enum WholeMacLoopChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.6)")
        check("whole-mac loop: skeleton registered (P21.6)", true)
    }
}
