import DaVinciKit
import Foundation

@MainActor
enum AnswersAndMarksChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.7)")
        check("answers and marks: skeleton registered (P21.7)", true)
    }
}
