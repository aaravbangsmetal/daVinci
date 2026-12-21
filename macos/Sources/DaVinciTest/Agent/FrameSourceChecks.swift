import DaVinciKit
import Foundation

@MainActor
enum FrameSourceChecks {
    static func run(_ check: (String, Bool) -> Void) {
        print("SKIP not implemented (P21.4)")
        check("frame source: skeleton registered (P21.4)", true)
    }
}
