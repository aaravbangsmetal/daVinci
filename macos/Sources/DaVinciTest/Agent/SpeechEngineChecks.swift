import DaVinciKit
import Foundation

@MainActor
enum SpeechEngineChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P20.7)")
        check("speech engine: skeleton registered (P20.7)", true)
    }
}
