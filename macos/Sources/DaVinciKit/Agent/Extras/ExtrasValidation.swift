import Foundation
import Workspace

/// Shared parameter checks for the P19.10 extras.
enum AgentExtrasValidation {
    static func pane(_ raw: JSONValue?) throws -> String {
        guard let pane = raw?.stringValue, WorkspaceID(pane) != nil else {
            throw AgentError(code: "invalid_params", message: "pane must be a 32-digit id")
        }
        return pane
    }

    static func object(_ params: JSONValue) throws -> [String: JSONValue] {
        guard let object = params.objectValue else {
            throw AgentError(code: "invalid_params", message: "params must be an object")
        }
        return object
    }
}
