import CoreGraphics
import DaVinciKit
import Foundation

/// The state and element table of the P21.6 fixture app: a form, a search
/// field, a confirmation sheet, a list, a canvas and a secure field. The
/// `FixtureAppWindow` shows it in AppKit; the `FixtureStepExecutor` drives the
/// same model through the whole-Mac protocols, so the scripted scenarios run
/// with or without an Accessibility grant.
public final class FixtureAppModel: @unchecked Sendable {
    public enum Field: String, Sendable {
        case name
        case search
        case message
        case password
    }

    private let lock = NSLock()
    private var fields: [String: String] = [
        Field.name.rawValue: "",
        Field.search.rawValue: "",
        Field.message.rawValue: "",
        Field.password.rawValue: "fixture-secret-value",
    ]
    private var sheetIsOpen = false
    private var submitted = 0
    private var sent = 0
    private var sheetDone = 0
    private var offset: Double = 0
    private var squares: [CGRect] = []
    private var focused: Int?
    private var origin: CGPoint = CGPoint(x: 100, y: 100)

    public let listItems = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta"]

    public init() {}

    public static let windowSize = CGSize(width: 520, height: 420)

    public var windowFrame: CGRect {
        lock.lock(); defer { lock.unlock() }
        return CGRect(origin: origin, size: Self.windowSize)
    }

    public func setOrigin(_ point: CGPoint) {
        lock.lock(); defer { lock.unlock() }
        origin = point
    }

    // MARK: Reading

    public var isSheetOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return sheetIsOpen
    }

    public var submitCount: Int {
        lock.lock(); defer { lock.unlock() }
        return submitted
    }

    public var sendCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sent
    }

    public var sheetDoneCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sheetDone
    }

    public var listOffset: Double {
        lock.lock(); defer { lock.unlock() }
        return offset
    }

    public var drawnSquares: [CGRect] {
        lock.lock(); defer { lock.unlock() }
        return squares
    }

    public var focusedIndex: Int? {
        lock.lock(); defer { lock.unlock() }
        return focused
    }

    public func fieldValue(_ field: Field) -> String {
        lock.lock(); defer { lock.unlock() }
        return fields[field.rawValue] ?? ""
    }

    public func elements() -> [Element] {
        lock.lock(); defer { lock.unlock() }
        return makeElements(
            origin: origin,
            sheetOpen: sheetIsOpen,
            fields: fields,
            submitted: submitted,
            sent: sent,
            sheetDone: sheetDone,
            offset: offset,
            squares: squares
        )
    }

    private func makeElements(
        origin: CGPoint,
        sheetOpen: Bool,
        fields: [String: String],
        submitted: Int,
        sent: Int,
        sheetDone: Int,
        offset: Double,
        squares: [CGRect]
    ) -> [Element] {
        var list: [Element] = []
        func add(
            role: String,
            name: String,
            value: String? = nil,
            frame: CGRect,
            actions: [String] = [],
            secure: Bool = false
        ) {
            list.append(
                Element(
                    index: list.count + 1,
                    role: role,
                    name: name,
                    value: value,
                    frame: frame,
                    actions: actions,
                    isSecure: secure
                )
            )
        }
        let x = origin.x
        let y = origin.y
        if sheetOpen {
            add(
                role: "button",
                name: "Done",
                frame: CGRect(x: x + 180, y: y + 200, width: 100, height: 32),
                actions: ["AXPress"]
            )
        }
        add(
            role: "text field",
            name: "Name",
            value: fields[Field.name.rawValue] ?? "",
            frame: CGRect(x: x + 20, y: y + 360, width: 220, height: 24),
            actions: ["AXPress"]
        )
        add(
            role: "text field",
            name: "Search",
            value: fields[Field.search.rawValue] ?? "",
            frame: CGRect(x: x + 20, y: y + 320, width: 220, height: 24),
            actions: ["AXPress"]
        )
        add(
            role: "button",
            name: "Submit",
            frame: CGRect(x: x + 260, y: y + 360, width: 100, height: 32),
            actions: ["AXPress"]
        )
        add(
            role: "button",
            name: "Open Sheet",
            frame: CGRect(x: x + 260, y: y + 320, width: 120, height: 32),
            actions: ["AXPress"]
        )
        add(
            role: "button",
            name: "Send",
            frame: CGRect(x: x + 20, y: y + 280, width: 100, height: 32),
            actions: ["AXPress"]
        )
        add(
            role: "secure text field",
            name: "Password",
            value: nil,
            frame: CGRect(x: x + 20, y: y + 240, width: 220, height: 24),
            secure: true
        )
        add(
            role: "list",
            name: "List",
            value: "offset \(Int(offset.rounded()))",
            frame: CGRect(x: x + 20, y: y + 120, width: 220, height: 100)
        )
        add(
            role: "canvas",
            name: "Canvas",
            value: "\(squares.count) shapes",
            frame: CGRect(x: x + 260, y: y + 110, width: 220, height: 190),
            actions: ["AXPress"]
        )
        add(
            role: "static text",
            name: "Status",
            value: "submitted \(submitted) sent \(sent) done \(sheetDone)",
            frame: CGRect(x: x + 20, y: y + 80, width: 300, height: 20)
        )
        return list
    }

    // MARK: Mutations

    @discardableResult
    public func setField(_ field: Field, value: String) -> Bool {
        guard field != .password else { return false }
        lock.lock(); defer { lock.unlock() }
        fields[field.rawValue] = value
        return true
    }

    @discardableResult
    public func appendText(_ text: String, to index: Int?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let index else { return false }
        let elements = makeElements(
            origin: origin,
            sheetOpen: sheetIsOpen,
            fields: fields,
            submitted: submitted,
            sent: sent,
            sheetDone: sheetDone,
            offset: offset,
            squares: squares
        )
        guard let element = elements.first(where: { $0.index == index }),
              let field = Self.field(forElementName: element.name), field != .password
        else { return false }
        fields[field.rawValue] = (fields[field.rawValue] ?? "") + text
        return true
    }

    public func focus(_ index: Int?) {
        lock.lock(); defer { lock.unlock() }
        focused = index
    }

    public func performPress(named name: String) -> Bool {
        lock.lock()
        if name == "Submit" {
            submitted += 1
            lock.unlock()
            return true
        }
        if name == "Open Sheet" {
            sheetIsOpen = true
            lock.unlock()
            return true
        }
        if name == "Send" {
            sent += 1
            lock.unlock()
            return true
        }
        if name == "Done", sheetIsOpen {
            sheetIsOpen = false
            sheetDone += 1
            lock.unlock()
            return true
        }
        lock.unlock()
        return false
    }

    public func scroll(by delta: Double) {
        lock.lock(); defer { lock.unlock() }
        offset += delta
    }

    @discardableResult
    public func drawSquare(from: CGPoint, to: CGPoint) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let canvas = CGRect(x: origin.x + 260, y: origin.y + 110, width: 220, height: 190)
        guard canvas.contains(from), canvas.contains(to) else { return false }
        let rect = CGRect(
            x: min(from.x, to.x),
            y: min(from.y, to.y),
            width: abs(to.x - from.x),
            height: abs(to.y - from.y)
        )
        guard rect.width > 0, rect.height > 0 else { return false }
        squares.append(rect)
        return true
    }

    public static func field(forElementName name: String) -> Field? {
        switch name {
        case "Name": return .name
        case "Search": return .search
        case "Message": return .message
        case "Password": return .password
        default: return nil
        }
    }
}
