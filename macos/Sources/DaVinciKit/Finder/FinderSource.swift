import Foundation

/// The workspace seam for the finder.
///
/// The pane, tab and window tree stays with its owner. A host supplies an
/// immutable snapshot when the panel opens and resolves the chosen action.
/// Returning false means the action no longer applies (the pane closed while
/// the panel was open), so the panel stays up instead of dismissing silently.
@MainActor
public protocol FinderSource: AnyObject {
    func finderItems() -> [FinderItem]
    func performFinderAction(_ action: FinderAction) -> Bool
}
