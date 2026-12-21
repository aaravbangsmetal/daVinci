import DaVinciKit
import Foundation

@MainActor
enum ConsentChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P19.8)")
        check("consent: skeleton registered (P19.8)", true)
    }
}
