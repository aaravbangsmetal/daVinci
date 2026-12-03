import Foundation

public enum BoxLineStyle: String, Equatable, Sendable {
    case light
    case heavy
    case double
}

public struct BoxArc: Equatable, Sendable {
    public enum Corner: String, Equatable, Sendable {
        case topLeft = "top-left"
        case topRight = "top-right"
        case bottomLeft = "bottom-left"
        case bottomRight = "bottom-right"
    }

    public var style: BoxLineStyle
    public var corner: Corner

    public init(style: BoxLineStyle, corner: Corner) {
        self.style = style
        self.corner = corner
    }
}

public enum BoxDiagonal: String, Equatable, Sendable {
    case upperRightToLowerLeft = "upper-right-to-lower-left"
    case upperLeftToLowerRight = "upper-left-to-lower-right"
}

/// A box-drawing character described by the edges it joins and the weight of
/// each edge. Geometry is generated from this description so line ends meet at
/// the exact cell edge and centre.
public struct BoxGlyph: Equatable, Sendable {
    public var north: BoxLineStyle?
    public var east: BoxLineStyle?
    public var south: BoxLineStyle?
    public var west: BoxLineStyle?
    public var dash: Int?
    public var arc: BoxArc?
    public var diagonals: [BoxDiagonal]

    public init(
        north: BoxLineStyle? = nil,
        east: BoxLineStyle? = nil,
        south: BoxLineStyle? = nil,
        west: BoxLineStyle? = nil,
        dash: Int? = nil,
        arc: BoxArc? = nil,
        diagonals: [BoxDiagonal] = []
    ) {
        self.north = north
        self.east = east
        self.south = south
        self.west = west
        self.dash = dash
        self.arc = arc
        self.diagonals = diagonals
    }
}

/// A glyph the renderer draws itself instead of asking a font. Procedural
/// geometry is what makes box art join seamlessly across cell boundaries.
public enum ProceduralGlyph: Equatable, Sendable {
    case box(BoxGlyph)
    case block(UInt32)
    case braille(UInt32)
    case powerline(UInt32)

    public static func forScalar(_ scalar: Unicode.Scalar) -> ProceduralGlyph? {
        switch scalar.value {
        case 0x2500...0x257F:
            guard let glyph = BoxGlyph.blockTable[scalar.value] else { return nil }
            return .box(glyph)
        case 0x2580...0x259F:
            return .block(scalar.value)
        case 0x2800...0x28FF:
            return .braille(scalar.value)
        case 0xE0B0...0xE0BB:
            return .powerline(scalar.value)
        default:
            return nil
        }
    }

    public var category: String {
        switch self {
        case .box: return "box"
        case .block: return "block"
        case .braille: return "braille"
        case .powerline: return "powerline"
        }
    }
}
