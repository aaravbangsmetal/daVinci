import AppKit
import CoreGraphics
import Foundation

/// Bounds for `pane.image`. The response travels in one app endpoint frame,
/// so the encoded result must also stay under the shared 256 KiB payload
/// limit; the 2 MiB PNG cap is the protocol's image ceiling.
enum AgentPaneImageLimits {
    static let defaultMaxEdge = 1024
    static let minimumMaxEdge = 1
    static let maxPNGBytes = 2 * 1024 * 1024
    static let maxResponseBytes = AgentEndpointLimits.framePayloadBytes - 512
}

@MainActor
enum AgentPaneImageRenderer {
    static func render(view: NSView, maxEdge: Int) -> JSONValue? {
        guard let image = capture(view) else { return nil }
        let requested = max(AgentPaneImageLimits.minimumMaxEdge, maxEdge)
        var edge = min(requested, max(image.width, image.height))
        while edge >= AgentPaneImageLimits.minimumMaxEdge {
            let scaled = downscale(image, maxEdge: edge)
            guard let png = pngData(scaled) else { return nil }
            let result: JSONValue = .object([
                "png_base64": .string(png.base64EncodedString()),
                "width": .number(Double(scaled.width)),
                "height": .number(Double(scaled.height)),
            ])
            if png.count <= AgentPaneImageLimits.maxPNGBytes,
               AgentJSON.encode(result).count <= AgentPaneImageLimits.maxResponseBytes
            {
                return result
            }
            if edge <= AgentPaneImageLimits.minimumMaxEdge { break }
            edge = max(AgentPaneImageLimits.minimumMaxEdge, edge * 3 / 4)
        }
        return nil
    }

    static func capture(_ view: NSView) -> CGImage? {
        let bounds = view.bounds
        guard bounds.width >= 1, bounds.height >= 1 else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        view.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    static func downscale(_ image: CGImage, maxEdge: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard maxEdge > 0, maxEdge < longest else { return image }
        let factor = Double(maxEdge) / Double(longest)
        let width = max(1, Int((Double(image.width) * factor).rounded()))
        let height = max(1, Int((Double(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    static func pngData(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: image.width, height: image.height)
        return rep.representation(using: .png, properties: [:])
    }
}

/// `pane.image {pane, max_edge?}` (docs/protocol.md#app-methods): the pane's
/// view rendered to PNG, longest edge capped at `max_edge` and the encoded
/// result capped at 2 MiB (and the endpoint's frame limit).
@MainActor
struct PaneImageHandler: AgentHandler {
    let method = "pane.image"
    let effect: AgentEffect = .readContent

    func handle(_ params: JSONValue, _ context: AgentCallContext) async throws -> JSONValue {
        let object = try AgentExtrasValidation.object(params)
        let pane = try AgentExtrasValidation.pane(object["pane"])
        var maxEdge = AgentPaneImageLimits.defaultMaxEdge
        if let raw = object["max_edge"] {
            guard let number = raw.numberValue,
                  number.isFinite,
                  number == number.rounded(),
                  number >= Double(AgentPaneImageLimits.minimumMaxEdge),
                  number <= 32_768
            else {
                throw AgentError(
                    code: "invalid_params",
                    message: "max_edge must be a positive whole number"
                )
            }
            maxEdge = Int(number)
        }
        guard let host = AgentWindowRegistry.shared.host(ofPane: pane),
              let view = host.session.paneView(forPaneID: pane)
        else {
            throw AgentError(code: "not_found", message: "no such pane")
        }
        guard let result = AgentPaneImageRenderer.render(view: view, maxEdge: maxEdge) else {
            throw AgentError(code: "internal", message: "the pane could not be rendered")
        }
        return result
    }
}
