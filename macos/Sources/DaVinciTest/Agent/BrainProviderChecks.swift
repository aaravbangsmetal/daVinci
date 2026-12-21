import DaVinciKit
import Foundation

@MainActor
enum BrainProviderChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.4)")
        check("brain providers: skeleton registered (P20.4)", true)
    }
}
