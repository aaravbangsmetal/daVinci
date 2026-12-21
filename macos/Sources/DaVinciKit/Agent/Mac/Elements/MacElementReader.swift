import ApplicationServices
import CoreGraphics
import Foundation

/// Where an element sits on screen. Frames are in screen points; rows report
/// them in the turn's frame pixels through `MacFrameMapping`.
public enum MacElementContext: String, Equatable, Sendable {
    case window
    case sheet
    case menu

    public var tag: String? {
        switch self {
        case .window: nil
        case .sheet: "(in open sheet)"
        case .menu: "(in open menu)"
        }
    }
}

/// One kept element of the target app's table.
public struct MacElement: Equatable, Sendable {
    public let number: Int
    public let role: String
    public let axRole: String
    public let name: String
    public let value: String?
    public let frame: CGRect
    public let enabled: Bool
    public let context: MacElementContext
    public let actions: [String]

    public init(
        number: Int,
        role: String,
        axRole: String,
        name: String,
        value: String?,
        frame: CGRect,
        enabled: Bool,
        context: MacElementContext,
        actions: [String] = []
    ) {
        self.number = number
        self.role = role
        self.axRole = axRole
        self.name = name
        self.value = value
        self.frame = frame
        self.enabled = enabled
        self.context = context
        self.actions = actions
    }
}

/// A kept element paired with the live node it came from. The node is only
/// used on the reader's serial queue while an action runs.
public struct MacElementBinding {
    public let element: MacElement
    public let node: MacAXNode
}

public struct MacElementQuery: Equatable, Sendable {
    public var maxDepth: Int
    public var maxElements: Int
    public var maxVisited: Int

    public init(maxDepth: Int = 12, maxElements: Int = 300, maxVisited: Int = 4_000) {
        self.maxDepth = maxDepth
        self.maxElements = maxElements
        self.maxVisited = maxVisited
    }
}

/// Breadth-first Accessibility reader with a bounded depth, a bounded element
/// count and strict secure-field exclusion.
public enum MacElementReader {
    public static let defaultQuery = MacElementQuery()

    private static let actionableRoles: [String: String] = [
        "AXButton": "button",
        "AXLink": "link",
        "AXTextField": "text field",
        "AXTextArea": "text area",
        "AXCheckBox": "checkbox",
        "AXRadioButton": "radio",
        "AXPopUpButton": "pop-up",
        "AXMenuButton": "pop-up",
        "AXMenuItem": "menu item",
        "AXTabGroup": "tabs",
        "AXRow": "row",
        "AXCell": "cell",
        "AXSlider": "slider",
        "AXStaticText": "static text",
    ]

    private static let fieldRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXPopUpButton", "AXComboBox",
        "AXCheckBox", "AXRadioButton", "AXSlider",
    ]

    /// Heuristic distance for "static text near a field": the same row band
    /// (24 pt vertically) within 160 pt horizontally of a kept field.
    private static let nearbyHorizontalRange: CGFloat = 160
    private static let nearbyRowTolerance: CGFloat = 24

    public static func bindings(
        in application: MacAXApplication,
        query: MacElementQuery = defaultQuery
    ) -> [MacElementBinding] {
        var roots: [(node: MacAXNode, context: MacElementContext)] = []
        var seen = Set<Int>()
        if let window = application.focusedWindow(), seen.insert(window.axIdentity).inserted {
            roots.append((window, .window))
        }
        for window in application.windows() where seen.insert(window.axIdentity).inserted {
            roots.append((window, .window))
        }
        if let menuBar = application.menuBar(), seen.insert(menuBar.axIdentity).inserted {
            roots.append((menuBar, .menu))
        }

        var kept: [MacElementBinding] = []
        var visited = 0
        let maxVisited = max(1, query.maxVisited)
        let maxDepth = max(0, query.maxDepth)
        let maxElements = max(0, query.maxElements)

        // Each root is read breadth-first in turn: the focused window first,
        // then the other windows, then open menus. Within a root the order is
        // level by level.
        for root in roots {
            var queue: [(node: MacAXNode, depth: Int, context: MacElementContext)] = [(root.node, 0, root.context)]
            var index = 0
            while index < queue.count, visited < maxVisited, kept.count < maxElements {
                let current = queue[index]
                index += 1
                visited += 1

                let axRole = MacAXValue.string(current.node.axValue(kAXRoleAttribute)) ?? ""
                let subrole = MacAXValue.string(current.node.axValue(kAXSubroleAttribute)) ?? ""
                let isSecure = axRole == "AXSecureTextField" || subrole == "AXSecureTextField"
                if isSecure {
                    // A secure field and its whole subtree are never read or listed.
                    continue
                }

                var context = current.context
                if axRole == "AXSheet" {
                    context = .sheet
                } else if axRole == "AXMenu" || axRole == "AXMenuBarItem" {
                    context = .menu
                }

                if current.depth <= maxDepth, let role = actionableRoles[axRole] {
                    if let element = read(
                        node: current.node,
                        number: kept.count + 1,
                        role: role,
                        axRole: axRole,
                        context: context
                    ) {
                        kept.append(MacElementBinding(element: element, node: current.node))
                        if kept.count >= maxElements { break }
                    }
                }

                guard current.depth < maxDepth else { continue }
                let children = current.node.axChildren()
                for child in children {
                    if !seen.insert(child.axIdentity).inserted { continue }
                    queue.append((child, current.depth + 1, context))
                }
            }
            if kept.count >= maxElements || visited >= maxVisited { break }
        }

        return filteringStaticText(kept)
    }

    public static func elements(
        in application: MacAXApplication,
        query: MacElementQuery = defaultQuery
    ) -> [MacElement] {
        bindings(in: application, query: query).map(\.element)
    }

    private static func read(
        node: MacAXNode,
        number: Int,
        role: String,
        axRole: String,
        context: MacElementContext
    ) -> MacElement? {
        let frame: CGRect
        if let position = MacAXValue.point(node.axValue(kAXPositionAttribute)),
           let size = MacAXValue.size(node.axValue(kAXSizeAttribute)) {
            frame = CGRect(origin: position, size: size)
        } else {
            frame = MacAXValue.rect(node.axValue("AXFrame")) ?? .zero
        }

        // Name comes from title, description, placeholder, help, then identifier.
        let name = [
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXPlaceholderValueAttribute,
            kAXHelpAttribute,
            kAXIdentifierAttribute,
        ]
            .lazy
            .compactMap { MacAXValue.string(node.axValue($0)) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""

        // Values are read only for non-secure nodes; secure nodes never reach here.
        let value: String?
        switch axRole {
        case "AXStaticText", "AXTextArea", "AXTextField", "AXSlider", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXButton", "AXLink":
            value = MacAXValue.string(node.axValue(kAXValueAttribute))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        default:
            value = nil
        }

        let enabled = MacAXValue.bool(node.axValue(kAXEnabledAttribute), default: true)
        let actions = (node.axValue("AXActionNames") as? [String]) ?? []

        return MacElement(
            number: number,
            role: role,
            axRole: axRole,
            name: truncatedName(name),
            value: value,
            frame: frame,
            enabled: enabled,
            context: context,
            actions: actions
        )
    }

    private static func truncatedName(_ name: String) -> String {
        let single = name.replacingOccurrences(of: "\n", with: " ")
        return single.count <= 120 ? single : String(single.prefix(120))
    }

    private static func filteringStaticText(_ bindings: [MacElementBinding]) -> [MacElementBinding] {
        let fields = bindings.filter { fieldRoles.contains($0.element.axRole) }
        guard !fields.isEmpty else {
            return bindings.filter { $0.element.axRole != "AXStaticText" }
        }
        let filtered = bindings.filter { binding in
            guard binding.element.axRole == "AXStaticText" else { return true }
            let frame = binding.element.frame
            guard frame.width > 0, frame.height > 0 else { return false }
            return fields.contains { field in
                let other = field.element.frame
                let verticalGap: CGFloat
                if frame.maxY < other.minY {
                    verticalGap = other.minY - frame.maxY
                } else if other.maxY < frame.minY {
                    verticalGap = frame.minY - other.maxY
                } else {
                    verticalGap = 0
                }
                let horizontalGap: CGFloat
                if frame.maxX < other.minX {
                    horizontalGap = other.minX - frame.maxX
                } else if other.maxX < frame.minX {
                    horizontalGap = frame.minX - other.maxX
                } else {
                    horizontalGap = 0
                }
                return verticalGap <= nearbyRowTolerance && horizontalGap <= nearbyHorizontalRange
            }
        }
        // Keep numbers contiguous after the static-text pass so a row's `#N`
        // always re-reads the same element.
        return renumbered(filtered)
    }

    private static func renumbered(_ bindings: [MacElementBinding]) -> [MacElementBinding] {
        bindings.enumerated().map { index, binding in
            guard binding.element.number != index + 1 else { return binding }
            let old = binding.element
            let element = MacElement(
                number: index + 1,
                role: old.role,
                axRole: old.axRole,
                name: old.name,
                value: old.value,
                frame: old.frame,
                enabled: old.enabled,
                context: old.context,
                actions: old.actions
            )
            return MacElementBinding(element: element, node: binding.node)
        }
    }
}
