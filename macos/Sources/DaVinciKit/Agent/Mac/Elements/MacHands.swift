import Foundation

/// The concrete whole-Mac surfaces other agent tasks use: the element table,
/// the step executor, the change-gated frame source and the stop switch. Each
/// conforms to its skeleton protocol.
public enum MacHands {
    public static let table = MacElementTableService.shared
    public static let executor = MacStepExecutor.shared
    public static let frames = MacFrameSource.shared
    public static let stop = StopSwitch.shared
}
