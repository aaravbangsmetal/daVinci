import Foundation

private final class Reporter {
    var failures = 0

    func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            print("ok: \(name)")
        } else {
            let extra = detail()
            print("FAIL: \(name)\(extra.isEmpty ? "" : " — \(extra)")")
            failures += 1
        }
    }
}

private func makeFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("davinci-files-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ name: String, bytes: Int, in folder: URL) throws {
    let data = Data(repeating: 0x61, count: bytes)
    try data.write(to: folder.appendingPathComponent(name))
}

private func names(_ entries: [FileEntry]) -> [String] {
    entries.map(\.name)
}

private func synthetic(count: Int) -> [FileEntry] {
    (0..<count).map { index -> FileEntry in
        let kind: FileKind = index % 50 == 0 ? .directory : .file
        let size = Int64(index % 977)
        let modified = Date(timeIntervalSince1970: Double(index % 4_001))
        let hidden = index % 20 == 0

        return FileEntry(
            name: "file-\(index)",
            kind: kind,
            size: size,
            modified: modified,
            isHidden: hidden
        )
    }
}

/// Poll the model until `done` holds, so a missed event fails instead of hanging.
private func waitUntil(
    _ listing: LocalFileListing,
    seconds: Double,
    _ done: @Sendable (ListingSnapshot) -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if done(await listing.snapshot()) { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return false
}

@main
struct FilesTestsMain {
    static func main() async {
        let reporter = Reporter()
        do {
            try await run(reporter)
        } catch {
            print("FAIL: unexpected error \(error)")
            reporter.failures += 1
        }
        if reporter.failures > 0 {
            print("\(reporter.failures) check(s) failed")
            exit(1)
        }
        print("all Files checks passed")
    }

    private static func run(_ reporter: Reporter) async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try write("b.txt", bytes: 30, in: folder)
        try write("A.txt", bytes: 10, in: folder)
        try write("a10.txt", bytes: 20, in: folder)
        try write("a2.txt", bytes: 40, in: folder)
        try write(".hidden", bytes: 1, in: folder)
        try write("Café.md", bytes: 5, in: folder)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("zdir"), withIntermediateDirectories: false
        )
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("link"), withDestinationURL: folder.appendingPathComponent("zdir")
        )

        let listing = LocalFileListing(directory: folder)
        try await listing.reload()
        var snapshot = await listing.snapshot()

        reporter.check("hidden files are off by default", !names(snapshot.entries).contains(".hidden"))
        reporter.check("total counts hidden entries too", snapshot.total == 8, "\(snapshot.total)")
        reporter.check("directories come first", snapshot.entries.first?.name == "zdir", "\(names(snapshot.entries))")
        let files = names(snapshot.entries).filter { $0.hasSuffix(".txt") }
        reporter.check("names sort the way Finder does", files == ["A.txt", "a2.txt", "a10.txt", "b.txt"], "\(files)")
        reporter.check(
            "a symlink to a directory is a symlink",
            snapshot.entries.first { $0.name == "link" }?.kind == .symlink
        )

        await listing.setOptions(ListingOptions(showHidden: true))
        snapshot = await listing.snapshot()
        reporter.check("hidden files show on request", names(snapshot.entries).contains(".hidden"))

        await listing.setOptions(ListingOptions(filter: "CAFE"))
        snapshot = await listing.snapshot()
        reporter.check(
            "filter ignores case and accents",
            names(snapshot.entries) == ["Café.md"],
            "\(names(snapshot.entries))"
        )

        await listing.setOptions(ListingOptions(filter: "zzz"))
        snapshot = await listing.snapshot()
        reporter.check("a filter with no match is empty, not an error", snapshot.entries.isEmpty)

        await listing.setOptions(ListingOptions(sortKey: .size, ascending: false, filter: ".txt"))
        snapshot = await listing.snapshot()
        reporter.check(
            "size sorts largest first when descending",
            names(snapshot.entries) == ["a2.txt", "b.txt", "a10.txt", "A.txt"],
            "\(names(snapshot.entries))"
        )

        // Changes inside the folder arrive without asking for a reload.
        await listing.setOptions(ListingOptions())
        await listing.startWatching()
        try await Task.sleep(for: .milliseconds(500))
        try write("new.txt", bytes: 3, in: folder)
        let added = await waitUntil(listing, seconds: 5) { $0.entries.contains { $0.name == "new.txt" } }
        reporter.check("a new file appears through the watcher", added)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("new.txt"))
        let removed = await waitUntil(listing, seconds: 5) { !$0.entries.contains { $0.name == "new.txt" } }
        reporter.check("a deleted file disappears through the watcher", removed)
        await listing.stopWatching()

        // Failures keep the old entries and report why.
        let missing = LocalFileListing(directory: folder.appendingPathComponent("nope"))
        do {
            try await missing.reload()
            reporter.check("a missing folder throws", false)
        } catch {
            reporter.check("a missing folder throws notADirectory", (error as? FileListingError) == .notADirectory)
        }
        let fileAsFolder = LocalFileListing(directory: folder.appendingPathComponent("b.txt"))
        do {
            try await fileAsFolder.reload()
            reporter.check("a file is not a folder", false)
        } catch {
            reporter.check("a file is not a folder", (error as? FileListingError) == .notADirectory)
        }

        // 100,000 entries: arranging happens off the caller and finishes in
        // a sensible time. The budget is loose so a slow CI machine passes.
        let big = synthetic(count: 100_000)
        let started = Date()
        let arranged = await Task.detached {
            FileListingArranger.arrange(big, with: ListingOptions(sortKey: .modified, showHidden: true))
        }.value
        let seconds = Date().timeIntervalSince(started)
        reporter.check("100,000 entries are all arranged", arranged.count == 100_000, "\(arranged.count)")
        reporter.check("100,000 entries arrange within 10 s", seconds < 10, "\(seconds) s")
        reporter.check(
            "directories stay first with 100,000 entries",
            arranged.prefix(2_000).allSatisfy { $0.kind == .directory }
        )
    }
}
