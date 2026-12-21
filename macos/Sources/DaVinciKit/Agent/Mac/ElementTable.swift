import CoreGraphics
import Darwin
import Foundation

/// One Accessibility element from the target app's current table.
public struct Element: Equatable, Sendable {
    public var index: Int
    public var role: String
    public var name: String
    public var value: String?
    public var frame: CGRect
    public var actions: [String]
    public var isSecure: Bool

    public init(
        index: Int,
        role: String,
        name: String,
        value: String? = nil,
        frame: CGRect = .zero,
        actions: [String] = [],
        isSecure: Bool = false
    ) {
        self.index = index
        self.role = role
        self.name = name
        self.value = value
        self.frame = frame
        self.actions = actions
        self.isSecure = isSecure
    }
}

/// Reads the numbered Accessibility elements of an app. P21.2 implements it.
public protocol ElementTable {
    func snapshot(pid: pid_t) async throws -> [Element]
}
