import DaVinciKit
import Foundation

@MainActor
enum StepGrammarChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.1)")
        check("step grammar: skeleton registered (P21.1)", true)
    }
}
