import CoreGraphics
import Foundation

/// The one-line table format the model reads:
/// `#12 button "Send" @x,y,w,h (in open sheet)`.
public enum MacElementRow {
    public static func text(for element: MacElement, mapping: MacFrameMapping) -> String {
        let rect = mapping.frameRect(fromScreenRect: element.frame)
        let x = Int(rect.minX.rounded())
        let y = Int(rect.minY.rounded())
        let width = Int(max(0, rect.width).rounded())
        let height = Int(max(0, rect.height).rounded())
        let name = escaped(element.name)
        var line = "#\(element.number) \(element.role) \"\(name)\" @\(x),\(y),\(width),\(height)"
        if let tag = element.context.tag {
            line += " \(tag)"
        }
        return line
    }

    public static func lines(for elements: [MacElement], mapping: MacFrameMapping) -> [String] {
        elements.map { text(for: $0, mapping: mapping) }
    }

    private static func escaped(_ name: String) -> String {
        name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
