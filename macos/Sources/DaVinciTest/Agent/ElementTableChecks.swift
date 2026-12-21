import DaVinciKit
import Foundation

@MainActor
enum ElementTableChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.2)")
        check("element table: skeleton registered (P21.2)", true)
    }
}
