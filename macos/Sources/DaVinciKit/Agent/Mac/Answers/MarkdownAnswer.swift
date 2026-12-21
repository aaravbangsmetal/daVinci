import AppKit
import Foundation

/// Renders answer Markdown with `AttributedString(markdown:)` into styled
/// AppKit text. Block structure becomes plain newlines and list bullets so a
/// read-only `NSTextView` shows headings, paragraphs, lists and code.
@MainActor
enum MarkdownAnswer {
    static func render(_ markdown: String, size: String?) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        let parsed = (try? AttributedString(markdown: markdown, options: options))
            ?? AttributedString(markdown)
        let output = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = DesignTokens.AskCard.lineSpacing
        paragraph.paragraphSpacing = DesignTokens.AskCard.paragraphSpacing
        paragraph.lineBreakMode = .byWordWrapping

        func baseAttributes(
            bold: Bool = false,
            italic: Bool = false,
            mono: Bool = false,
            extraScale: CGFloat = 1
        ) -> [NSAttributedString.Key: Any] {
            [
                .font: DesignTokens.AskCard.font(
                    for: size,
                    bold: bold,
                    italic: italic,
                    mono: mono,
                    extraScale: extraScale
                ),
                .foregroundColor: DesignTokens.Text.primary,
                .paragraphStyle: paragraph,
            ]
        }

        var lastBlockIdentity: Int?
        var lastWasHeader = false
        var isFirstBlock = true

        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let components = run.presentationIntent?.components ?? []
            let blockID = components.first?.identity
            let newBlock = blockID != lastBlockIdentity
            var headerLevel: Int?
            var listOrdinal: Int?
            var ordered = false
            var unordered = false
            var isCodeBlock = false
            for component in components {
                switch component.kind {
                case .header(let level): headerLevel = level
                case .listItem(let ordinal): listOrdinal = ordinal
                case .orderedList: ordered = true
                case .unorderedList: unordered = true
                case .codeBlock: isCodeBlock = true
                default: break
                }
            }
            if newBlock {
                if !isFirstBlock {
                    if lastWasHeader || headerLevel != nil {
                        output.append(NSAttributedString(string: "\n\n", attributes: baseAttributes()))
                    } else {
                        output.append(NSAttributedString(string: "\n", attributes: baseAttributes()))
                    }
                }
                if let ordinal = listOrdinal {
                    let prefix = unordered || !ordered ? "• " : "\(ordinal). "
                    if let ordinal = listOrdinal, !ordered, !unordered {
                        // The parser did not mark the list kind; a number
                        // still reads as an ordered item.
                        output.append(NSAttributedString(string: "\(ordinal). ", attributes: baseAttributes()))
                    } else {
                        output.append(NSAttributedString(string: prefix, attributes: baseAttributes()))
                    }
                }
                isFirstBlock = false
                lastBlockIdentity = blockID
                lastWasHeader = headerLevel != nil
            }
            let inline = run.inlinePresentationIntent ?? []
            let bold = headerLevel != nil || inline.contains(.stronglyEmphasized)
            let italic = inline.contains(.emphasized)
            let mono = isCodeBlock || inline.contains(.code)
            let scale: CGFloat
            if let headerLevel {
                scale = DesignTokens.AskCard.headingScale(level: headerLevel)
            } else {
                scale = isCodeBlock || inline.contains(.code) ? DesignTokens.AskCard.codeScale : 1
            }
            let attributes = baseAttributes(bold: bold, italic: italic, mono: mono, extraScale: scale)
            output.append(NSAttributedString(string: text, attributes: attributes))
        }
        if output.length == 0 {
            output.append(NSAttributedString(string: markdown, attributes: baseAttributes()))
        }
        return output
    }
}
