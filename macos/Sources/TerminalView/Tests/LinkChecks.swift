import AppKit
import Foundation

@MainActor
enum LinkChecks {
    static func run(_ check: (String, Bool) -> Void) {
        let metrics = TerminalMetrics(font: TerminalFont(family: "Menlo", size: 13))
        var resolver = LinkResolver(approvedSchemes: LinkResolver.defaultSchemes)

        let urlRow = row("See https://example.com/a_(b).")
        let urlFrame = frame([urlRow], columns: urlRow.count)
        check(
            "link: finds an implicit https target",
            resolver.link(row: 0, column: 6, in: urlFrame)?.target
                == .url(URL(string: "https://example.com/a_(b)")!)
        )
        check(
            "link: keeps balanced parentheses in a URL",
            resolver.link(row: 0, column: 28, in: urlFrame)?.target.displayString
                == "https://example.com/a_(b)"
        )

        let unsafeURL = frame([row("file:///etc/passwd")], columns: 18)
        check(
            "link: rejects the file scheme",
            resolver.link(row: 0, column: 2, in: unsafeURL) == nil
        )
        let scriptURL = frame([row("javascript:alert(1)")], columns: 20)
        check(
            "link: rejects script schemes",
            resolver.link(row: 0, column: 2, in: scriptURL) == nil
        )

        let spoofText = "https://safe.example"
        let spoofCells = spoofText.map {
            TerminalCell(text: String($0), isHyperlink: true)
        }
        let spoofFrame = frame([TerminalRow(cells: spoofCells)], columns: spoofCells.count)
        let spoofTarget = resolver.link(
            row: 0,
            column: 3,
            in: spoofFrame,
            hyperlinkURI: { _, _ in "https://evil.example/real" }
        )
        check(
            "link: explicit OSC 8 URI wins over spoofed text",
            spoofTarget?.target == .url(URL(string: "https://evil.example/real")!)
        )
        check(
            "link: hover preview shows the true target",
            spoofTarget?.target.displayString == "https://evil.example/real"
        )
        check(
            "link: explicit unapproved URI is dropped",
            resolver.link(
                row: 0,
                column: 3,
                in: spoofFrame,
                hyperlinkURI: { _, _ in "javascript:alert(1)" }
            ) == nil
        )
        check(
            "link: explicit link without a URI never falls back to text",
            resolver.link(row: 0, column: 3, in: spoofFrame) == nil
        )

        let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("davinci-links-\(UUID().uuidString)", isDirectory: true)
        let source = temporary.appendingPathComponent("src/main.swift")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try FileManager.default.createDirectory(
                at: source.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "print(1)\n".write(to: source, atomically: true, encoding: .utf8)
        } catch {
            check("link: temp file setup", false)
            return
        }

        let fileRow = row("open src/main.swift:12:3")
        let fileFrame = frame([fileRow], columns: fileRow.count)
        resolver.workingDirectory = temporary.path
        let fileLink = resolver.link(row: 0, column: 7, in: fileFrame)
        let expectedFile = FileLink(path: source.path, line: 12, column: 3)
        check("link: resolves a relative file and its line", fileLink?.target == .file(expectedFile))

        let missingRow = row("open src/missing.swift:4")
        let missingFrame = frame([missingRow], columns: missingRow.count)
        check(
            "link: missing files are not links",
            resolver.link(row: 0, column: 7, in: missingFrame) == nil
        )

        let homeResolver = LinkResolver(
            homeDirectory: "/Users/tester",
            fileExists: { $0 == "/Users/tester/src/main.swift" }
        )
        let homeRow = row("~/src/main.swift")
        let homeFrame = frame([homeRow], columns: homeRow.count)
        let homeLink = homeResolver.link(row: 0, column: 2, in: homeFrame)
        check(
            "link: expands tilde paths",
            homeLink?.target == .file(FileLink(path: "/Users/tester/src/main.swift"))
        )

        let wrappedTop = row("https://example.com/", wrapped: true)
        let wrappedBottom = row("very/long/path")
        let wrappedFrame = frame(
            [TerminalRow(cells: wrappedTop, softWrapped: true), TerminalRow(cells: wrappedBottom)],
            columns: max(wrappedTop.count, wrappedBottom.count)
        )
        check(
            "link: follows a URL across a soft wrap",
            resolver.link(row: 1, column: 3, in: wrappedFrame)?.target
                == .url(URL(string: "https://example.com/very/long/path")!)
        )

        viewChecks(metrics: metrics, check: check)
    }

    private static func viewChecks(metrics: TerminalMetrics, check: (String, Bool) -> Void) {
        let text = "https://safe.example"
        let cells = text.map { TerminalCell(text: String($0), isHyperlink: true) }
        let row = TerminalRow(cells: cells)
        let frame = self.frame([row], columns: cells.count)
        let source = FrameSource(frame)
        let links = LinkSource(uri: "https://evil.example/real")
        let opener = Opener()

        let view = TerminalView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: CGFloat(cells.count) * metrics.cellWidth,
                height: metrics.cellHeight
            )
        )
        view.frameSource = source
        view.linkSource = links
        view.linkOpener = opener

        let point = CGPoint(x: metrics.cellWidth * 2.5, y: metrics.cellHeight * 0.5)
        let hovered = view.updateHover(at: point, commandHeld: true)
        check("link: Command-hover resolves the true target", hovered?.target.displayString == "https://evil.example/real")
        check("link: hover state is visible to the host", view.hoveredLink == hovered)
        check("link: hover reads the mirror URI", links.queries == [2])

        _ = view.updateHover(at: point, commandHeld: false)
        check("link: hover without Command shows nothing", view.hoveredLink == nil)

        check("link: Command-click opens the true target", view.openLink(at: point))
        check("link: opener receives the true target", opener.opened == [.url(URL(string: "https://evil.example/real")!)])
    }

    private static func row(_ text: String, wrapped: Bool = false) -> [TerminalCell] {
        text.map { TerminalCell(text: String($0)) }
    }

    private static func frame(_ rows: [[TerminalCell]], columns: Int) -> TerminalFrame {
        TerminalFrame(
            columns: columns,
            rows: rows.count,
            screenRows: rows.map { TerminalRow(cells: $0) }
        )
    }

    private static func frame(_ rows: [TerminalRow], columns: Int) -> TerminalFrame {
        TerminalFrame(columns: columns, rows: rows.count, screenRows: rows)
    }
}

@MainActor
private final class FrameSource: TerminalFrameSource {
    var frame: TerminalFrame

    init(_ frame: TerminalFrame) {
        self.frame = frame
    }

    func acquireFrame() -> TerminalFrame? { frame }
    func releaseFrame() {}
}

@MainActor
private final class LinkSource: TerminalLinkSource {
    let uri: String
    var queries: [Int] = []

    init(uri: String) {
        self.uri = uri
    }

    func hyperlinkURI(column: Int, row: Int) -> String? {
        queries.append(column)
        return uri
    }
}

@MainActor
private final class Opener: LinkOpening {
    var opened: [LinkTarget] = []

    func open(_ target: LinkTarget) -> Bool {
        opened.append(target)
        return true
    }
}
