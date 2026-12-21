#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders the owner's logo (brand/daVinci-logo.svg) into the macOS app icon
// grid: a #FFFFFF tile with the #2A2A2A mark at the reference placement. The
// Icon Composer document, compiled Assets.car/AppIcon.icns and the site
// favicon all come from this one pass.

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default
let svgURL = root.appendingPathComponent("brand/daVinci-logo.svg")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("gen-app-icon: \(message)\n".utf8))
    exit(1)
}

func attribute(_ name: String, in tag: String) -> String? {
    let needle = " " + name + "=\""
    guard let start = tag.range(of: needle) else { return nil }
    let rest = tag[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}

struct SVGPathParser {
    private let chars: [Character]
    private var index = 0
    private let path = CGMutablePath()

    init(_ d: String) { chars = Array(d) }

    private mutating func skipSeparators() {
        while index < chars.count, chars[index] == " " || chars[index] == "\n" || chars[index] == "\t" || chars[index] == "," || chars[index] == "\r" {
            index += 1
        }
    }

    private mutating func number() -> CGFloat? {
        skipSeparators()
        let start = index
        if index < chars.count, chars[index] == "+" || chars[index] == "-" { index += 1 }
        var hasDigit = false
        while index < chars.count, chars[index].isNumber { index += 1; hasDigit = true }
        if index < chars.count, chars[index] == "." {
            index += 1
            while index < chars.count, chars[index].isNumber { index += 1; hasDigit = true }
        }
        if index < chars.count, chars[index] == "e" || chars[index] == "E" {
            let save = index
            index += 1
            if index < chars.count, chars[index] == "+" || chars[index] == "-" { index += 1 }
            var hasExponent = false
            while index < chars.count, chars[index].isNumber { index += 1; hasExponent = true }
            if !hasExponent { index = save }
        }
        guard hasDigit, let value = Double(String(chars[start..<index])) else { return nil }
        return CGFloat(value)
    }

    mutating func parse() -> CGPath? {
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var previousControl: CGPoint?
        var previousCommand: Character = " "
        var command: Character = " "
        while true {
            skipSeparators()
            if index >= chars.count { break }
            if chars[index].isLetter {
                command = chars[index]
                index += 1
            } else if command == " " {
                return nil
            }
            let relative = command.isLowercase
            switch Character(command.uppercased()) {
            case "Z":
                path.closeSubpath()
                current = subpathStart
                previousControl = nil
                previousCommand = "Z"
            case "M":
                guard let x = number(), let y = number() else { return nil }
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: point)
                current = point
                subpathStart = point
                command = relative ? "l" : "L"
                previousControl = nil
                previousCommand = "M"
            case "L":
                guard let x = number(), let y = number() else { return nil }
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: point)
                current = point
                previousControl = nil
                previousCommand = "L"
            case "H":
                guard let x = number() else { return nil }
                let point = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.addLine(to: point)
                current = point
                previousControl = nil
                previousCommand = "H"
            case "V":
                guard let y = number() else { return nil }
                let point = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.addLine(to: point)
                current = point
                previousControl = nil
                previousCommand = "V"
            case "C":
                guard let x1 = number(), let y1 = number(), let x2 = number(), let y2 = number(), let x = number(), let y = number() else { return nil }
                let c1 = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: point, control1: c1, control2: c2)
                previousControl = c2
                previousCommand = "C"
                current = point
            case "S":
                guard let x2 = number(), let y2 = number(), let x = number(), let y = number() else { return nil }
                let c1: CGPoint
                if previousCommand == "C" || previousCommand == "S", let last = previousControl {
                    c1 = CGPoint(x: 2 * current.x - last.x, y: 2 * current.y - last.y)
                } else {
                    c1 = current
                }
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: point, control1: c1, control2: c2)
                previousControl = c2
                previousCommand = "S"
                current = point
            case "Q":
                guard let x1 = number(), let y1 = number(), let x = number(), let y = number() else { return nil }
                let control = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: point, control: control)
                previousControl = control
                previousCommand = "Q"
                current = point
            default:
                return nil
            }
        }
        return path
    }
}

guard let svg = try? String(contentsOf: svgURL, encoding: .utf8) else { fail("missing brand/daVinci-logo.svg") }

var pathData: String?
var strokeWidth: CGFloat?
var markHex: String?
var viewBox = CGRect(x: 0, y: 0, width: 1024, height: 1024)
var scan = svg[...]
while let range = scan.range(of: "<path") {
    let rest = scan[range.lowerBound...]
    guard let end = rest.firstIndex(of: ">") else { break }
    let tag = String(rest[..<end])
    if let id = attribute("id", in: tag), id.hasPrefix("stroke0"), let d = attribute("d", in: tag) { pathData = d }
    if let raw = attribute("stroke-width", in: tag), let width = Double(raw) { strokeWidth = CGFloat(width) }
    scan = scan[rest.index(after: end)...]
}
if let range = svg.range(of: "<use") {
    let rest = svg[range.lowerBound...]
    if let end = rest.firstIndex(of: ">") { markHex = attribute("fill", in: String(rest[..<end])) }
}
if let raw = attribute("viewBox", in: svg) {
    let parts = raw.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
    if parts.count == 4 { viewBox = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]) }
}
guard let pathData, let strokeWidth, let markHex else { fail("logo SVG is missing its path, stroke width or fill") }

var parser = SVGPathParser(pathData)
guard let outline = parser.parse() else { fail("unsupported SVG path in brand/daVinci-logo.svg") }
let stroked = outline.copy(strokingWithWidth: strokeWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 4, transform: .identity)
let crescentPath = outline.subtracting(stroked.normalized(using: .winding), using: .winding)

func color(_ hex: String) -> CGColor {
    var digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else { fail("unsupported colour \(hex)") }
    return CGColor(
        srgbRed: CGFloat((value >> 16) & 0xff) / 255,
        green: CGFloat((value >> 8) & 0xff) / 255,
        blue: CGFloat(value & 0xff) / 255,
        alpha: 1
    )
}

let markColor = color(markHex)
let tileWhite = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { fail("could not create a bitmap context") }
    context.interpolationQuality = .high
    return context
}

func drawMark(in context: CGContext, scale: CGFloat, translateX: CGFloat, translateY: CGFloat, height: CGFloat) {
    context.saveGState()
    context.translateBy(x: translateX, y: height - translateY)
    context.scaleBy(x: scale, y: -scale)
    context.addRect(viewBox)
    context.clip()
    context.setFillColor(markColor)
    context.addPath(crescentPath)
    context.fillPath(using: .winding)
    context.restoreGState()
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fail("could not write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("could not finish \(url.path)") }
}

// Measure the clean mark at 4x and fit it to the reference placement:
// left 18.8 %, right inset 13.8 % (width 67 %), top 51.7 %, bottom inset 15.8 %.
let measureScale: CGFloat = 4
let measureWidth = Int((viewBox.width * measureScale).rounded(.up))
let measureHeight = Int((viewBox.height * measureScale).rounded(.up))
let measure = makeContext(measureWidth, measureHeight)
measure.saveGState()
measure.translateBy(x: 0, y: CGFloat(measureHeight))
measure.scaleBy(x: measureScale, y: -measureScale)
measure.addRect(viewBox)
measure.clip()
measure.setFillColor(markColor)
measure.addPath(crescentPath)
measure.fillPath(using: .winding)
measure.restoreGState()
guard let pixels = measure.data else { fail("no bitmap data") }
let bytes = pixels.assumingMemoryBound(to: UInt8.self)
var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
for y in 0..<measureHeight {
    for x in 0..<measureWidth where bytes[(y * measureWidth + x) * 4 + 3] >= 128 {
        if x < minX { minX = x }
        if x > maxX { maxX = x }
        if y < minY { minY = y }
        if y > maxY { maxY = y }
    }
}
guard maxX >= minX, maxY >= minY else { fail("the logo rendered empty") }
let sourceLeft = CGFloat(minX) / measureScale
let sourceTop = CGFloat(minY) / measureScale
let sourceWidth = CGFloat(maxX + 1 - minX) / measureScale
let canvas: CGFloat = 1024
let scale = (0.67 * canvas) / sourceWidth
let translateX = 0.188 * canvas - sourceLeft * scale
let translateY = 0.517 * canvas - sourceTop * scale

let layer = makeContext(Int(canvas), Int(canvas))
drawMark(in: layer, scale: scale, translateX: translateX, translateY: translateY, height: canvas)
guard let layerImage = layer.makeImage() else { fail("could not render the mark layer") }

let iconDirectory = root.appendingPathComponent("brand/AppIcon.icon")
let assetsDirectory = iconDirectory.appendingPathComponent("Assets")
try? fm.removeItem(at: assetsDirectory)
do {
    try fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
} catch {
    fail("could not create \(assetsDirectory.path): \(error)")
}
writePNG(layerImage, to: assetsDirectory.appendingPathComponent("mark.png"))

// Specializations, not a plain fill, keep the tile #FFFFFF and the mark
// #2A2A2A in light, dark and tinted appearances; a plain fill or layer colour
// would win and the system would derive a dark tile in dark mode.
let tileFill = "{ \"solid\" : \"extended-srgb:1.00000,1.00000,1.00000,1.00000\" }"
let markFill = "{ \"solid\" : \"extended-srgb:0.16471,0.16471,0.16471,1.00000\" }"
let iconJSON = """
{
  "fill-specializations" : [
    { "value" : \(tileFill) },
    { "appearance" : "dark", "value" : \(tileFill) },
    { "appearance" : "tinted", "value" : \(tileFill) }
  ],
  "groups" : [
    {
      "layers" : [
        {
          "glass" : false,
          "image-name" : "mark.png",
          "fill-specializations" : [
            { "value" : \(markFill) },
            { "appearance" : "dark", "value" : \(markFill) },
            { "appearance" : "tinted", "value" : \(markFill) }
          ]
        }
      ]
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}
"""
do {
    try iconJSON.write(to: iconDirectory.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
} catch {
    fail("could not write icon.json: \(error)")
}

func run(_ tool: String, _ arguments: [String]) -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = [tool] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    do { try process.run() } catch { fail("could not run \(tool): \(error)") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        FileHandle.standardError.write(data)
        fail("\(tool) failed with status \(process.terminationStatus)")
    }
    return data
}

let temporary = fm.temporaryDirectory.appendingPathComponent("davinci-icon-\(UUID().uuidString)")
let actoolOutput = temporary.appendingPathComponent("actool")
do {
    try fm.createDirectory(at: actoolOutput, withIntermediateDirectories: true)
} catch {
    fail("could not create a temporary directory: \(error)")
}
defer { try? fm.removeItem(at: temporary) }

let partialInfo = actoolOutput.appendingPathComponent("partial.plist")
_ = run("actool", [
    "--compile", actoolOutput.path,
    "--platform", "macosx",
    "--minimum-deployment-target", "14.0",
    "--app-icon", "AppIcon",
    "--standalone-icon-behavior", "all",
    "--errors", "--warnings",
    "--output-partial-info-plist", partialInfo.path,
    iconDirectory.path
])
let partial = (try? String(contentsOf: partialInfo, encoding: .utf8)) ?? ""
guard partial.contains("<key>CFBundleIconName</key>"), partial.contains("<key>CFBundleIconFile</key>") else {
    fail("actool did not declare the bundle icon keys")
}
for name in ["Assets.car", "AppIcon.icns"] {
    let source = actoolOutput.appendingPathComponent(name)
    let destination = root.appendingPathComponent("brand").appendingPathComponent(name)
    try? fm.removeItem(at: destination)
    do { try fm.copyItem(at: source, to: destination) } catch { fail("could not copy \(name): \(error)") }
}

// The legacy .icns carries the 1024 rendering in Apple's macOS icon grid; keep
// it beside the source as the pixel-checked master.
let iconset = temporary.appendingPathComponent("AppIcon.iconset")
_ = run("iconutil", ["-c", "iconset", "-o", iconset.path, root.appendingPathComponent("brand/AppIcon.icns").path])
let master = root.appendingPathComponent("brand/daVinci-icon-1024.png")
try? fm.removeItem(at: master)
do {
    try fm.copyItem(at: iconset.appendingPathComponent("icon_512x512@2x.png"), to: master)
} catch {
    fail("could not extract the 1024 icon rendering: \(error)")
}

func serialized(_ path: CGPath) -> String {
    func format(_ value: CGFloat) -> String { String(format: "%.3f", Double(value)) }
    var d = ""
    path.applyWithBlock { elementPointer in
        let element = elementPointer.pointee
        switch element.type {
        case .moveToPoint:
            d += "M\(format(element.points[0].x)) \(format(element.points[0].y))"
        case .addLineToPoint:
            d += "L\(format(element.points[0].x)) \(format(element.points[0].y))"
        case .addQuadCurveToPoint:
            d += "Q\(format(element.points[0].x)) \(format(element.points[0].y)) \(format(element.points[1].x)) \(format(element.points[1].y))"
        case .addCurveToPoint:
            d += "C\(format(element.points[0].x)) \(format(element.points[0].y)) \(format(element.points[1].x)) \(format(element.points[1].y)) \(format(element.points[2].x)) \(format(element.points[2].y))"
        case .closeSubpath:
            d += "Z"
        @unknown default:
            break
        }
    }
    return d
}

let markD = serialized(crescentPath)
let markTransform = String(format: "translate(%.4f %.4f) scale(%.6f)", Double(translateX), Double(translateY), Double(scale))
let siteDirectory = root.appendingPathComponent("site")
let faviconSVG = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <rect width="1024" height="1024" rx="290" fill="#FFFFFF"/>
  <path transform="\(markTransform)" d="\(markD)" fill="\(markHex)"/>
</svg>

"""
do {
    try faviconSVG.write(to: siteDirectory.appendingPathComponent("favicon.svg"), atomically: true, encoding: .utf8)
} catch {
    fail("could not write favicon.svg: \(error)")
}

// PNG fallback for the favicon, drawn at 32 px from the same geometry.
let faviconSize = 32
let favicon = makeContext(faviconSize, faviconSize)
let siteScale = CGFloat(faviconSize) / canvas
favicon.setFillColor(tileWhite)
favicon.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: faviconSize, height: faviconSize), cornerWidth: 290 * siteScale, cornerHeight: 290 * siteScale, transform: nil))
favicon.fillPath()
drawMark(in: favicon, scale: scale * siteScale, translateX: translateX * siteScale, translateY: translateY * siteScale, height: CGFloat(faviconSize))
guard let faviconImage = favicon.makeImage() else { fail("could not render favicon.png") }
writePNG(faviconImage, to: siteDirectory.appendingPathComponent("favicon.png"))

print("gen-app-icon: mark scale \(String(format: "%.4f", Double(scale))), layer \(Int(canvas))x\(Int(canvas)), width ratio 0.670, height ratio \(String(format: "%.3f", Double((CGFloat(maxY + 1 - minY) / measureScale * scale) / canvas)))")
