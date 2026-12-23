import AppKit

/// A click-through companion surface. The status menu retains the whole run
/// when there are more steps than can comfortably fit beside the pointer.
@MainActor
final class AskStepList {
    let surface: NSView
    private let stack = NSStackView()

    init() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = DesignTokens.Ask.capsuleSpacing
        let inset = DesignTokens.Ask.capsulePadding
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        surface = GlassSurface.makePanel(content: stack, cornerRadius: DesignTokens.Ask.cardCornerRadius)
    }

    func update(_ steps: [AskStepLine]) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let visible = steps.suffix(DesignTokens.Ask.stepListRows)
        let earlier = steps.count - visible.count
        let heading = NSTextField(labelWithString: earlier > 0 ? "Last \(visible.count) of \(steps.count) steps" : "Current Run")
        heading.font = DesignTokens.Font.headline
        stack.addArrangedSubview(heading)
        let width = DesignTokens.Companion.bubbleMaxWidth
        for step in visible {
            let symbol = NSImageView()
            symbol.image = NSImage(systemSymbolName: step.result.symbolName, accessibilityDescription: nil)
            symbol.symbolConfiguration = NSImage.SymbolConfiguration(
                pointSize: DesignTokens.Ask.statusSymbol, weight: .regular
            )
            symbol.contentTintColor = step.result == .pending ? .controlAccentColor : DesignTokens.Text.secondary
            symbol.widthAnchor.constraint(equalToConstant: DesignTokens.Ask.statusSymbol).isActive = true

            let title = NSTextField(labelWithString: step.title)
            title.font = DesignTokens.Font.callout
            title.lineBreakMode = .byTruncatingTail
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let status = NSTextField(labelWithString: step.result.label)
            status.font = DesignTokens.Font.caption1
            status.textColor = DesignTokens.Text.secondary
            status.setContentHuggingPriority(.required, for: .horizontal)
            let row = NSStackView(views: [symbol, title, status])
            row.distribution = .fill
            row.spacing = DesignTokens.Ask.pointerGap
            row.alignment = .centerY
            row.widthAnchor.constraint(equalToConstant: width - 2 * DesignTokens.Ask.capsulePadding).isActive = true
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.staticText)
            row.setAccessibilityLabel("\(step.title), \(step.result.accessibilityLabel)")
            stack.addArrangedSubview(row)
        }
        surface.setFrameSize(NSSize(width: width, height: ceil(stack.fittingSize.height)))
    }

    /// Try both sides of the companion before moving above or below it.
    func place(beside anchor: CGRect, in bounds: CGRect) {
        let gap = DesignTokens.Ask.pointerGap
        let area = bounds.insetBy(dx: DesignTokens.Ask.screenInset, dy: DesignTokens.Ask.screenInset)
        let size = surface.frame.size
        let origins = [
            CGPoint(x: anchor.maxX + gap, y: anchor.maxY - size.height),
            CGPoint(x: anchor.minX - gap - size.width, y: anchor.maxY - size.height),
            CGPoint(x: anchor.minX, y: anchor.minY - gap - size.height),
            CGPoint(x: anchor.minX, y: anchor.maxY + gap),
        ]
        for origin in origins {
            let x = max(area.minX, min(origin.x, area.maxX - size.width))
            let y = max(area.minY, min(origin.y, area.maxY - size.height))
            let point = CGPoint(x: x, y: y)
            surface.setFrameOrigin(point)
            if !surface.frame.intersects(anchor) { break }
        }
    }
}
