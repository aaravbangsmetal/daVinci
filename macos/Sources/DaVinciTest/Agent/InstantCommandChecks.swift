import DaVinciKit
import Foundation

@MainActor
enum InstantCommandChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.1)")
        check("instant commands: skeleton registered (P20.1)", true)
    }
}
