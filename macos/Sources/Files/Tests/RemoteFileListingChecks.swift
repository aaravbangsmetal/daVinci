import Foundation

private final class Reporter {
    var failures = 0

    func check(_ name: String, _ condition: Bool) {
        if condition {
            print("ok: \(name)")
        } else {
            print("FAIL: \(name)")
            failures += 1
        }
    }
}

@main
struct RemoteFileListingChecks {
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
        print("all remote Files checks passed")
    }

    private static func run(_ reporter: Reporter) async throws {
        let records = [
            record("z.txt", kind: .file, size: 30),
            record("a10.txt", kind: .file, size: 20),
            record("a2.txt", kind: .file, size: -1),
            record(".hidden", kind: .file, size: 1),
            record("folder", kind: .directory, size: 0),
            record("../outside", kind: .file, size: 5),
            record("sub/file", kind: .file, size: 5),
            record("back\\slash", kind: .file, size: 5),
            record(".", kind: .directory, size: 0),
            record("..", kind: .directory, size: 0),
            record("   ", kind: .file, size: 5),
            record("line\nbreak", kind: .file, size: 5),
        ]
        let listing = try RemoteFileListing(
            machine: "dev@example.test",
            directory: "/home//dev/docs/",
            loader: { machine, directory in
                guard machine == "dev@example.test", directory == "/home/dev/docs" else {
                    throw RemoteFileListingError.invalidMachine
                }
                return RemoteFileListingResult(directory: directory, entries: records)
            }
        )
        try await listing.reload()

        var snapshot = await listing.snapshot()
        let visibleNames = snapshot.entries.map(\.name)
        reporter.check("remote directory is normalized", snapshot.directory == "/home/dev/docs")
        reporter.check("machine identity is preserved", snapshot.machine == "dev@example.test")
        reporter.check("unsafe names are dropped", visibleNames == ["folder", "a2.txt", "a10.txt", "z.txt"])
        reporter.check("total includes hidden entries but excludes unsafe names", snapshot.total == 5)
        reporter.check("negative remote sizes are clamped", snapshot.entries.first { $0.name == "a2.txt" }?.size == 0)
        reporter.check("directories sort first", snapshot.entries.first?.kind == .directory)

        guard let entry = snapshot.entries.first(where: { $0.name == "a2.txt" }) else {
            reporter.check("the listed entry is available for path resolution", false)
            return
        }
        reporter.check(
            "a listed name resolves below the selected directory",
            try await listing.path(for: entry) == "/home/dev/docs/a2.txt"
        )
        do {
            _ = try await listing.path(for: FileEntry(
                name: "../outside",
                kind: .file,
                size: 0,
                modified: .distantPast,
                isHidden: false
            ))
            reporter.check("a forged traversal path is refused", false)
        } catch RemoteFileListingError.entryNotListed {
            reporter.check("a forged traversal path is refused", true)
        }

        await listing.setOptions(ListingOptions(showHidden: true))
        snapshot = await listing.snapshot()
        reporter.check(
            "hidden names are included when requested",
            snapshot.entries.contains { $0.name == ".hidden" }
        )
        await listing.setOptions(ListingOptions(showHidden: true, filter: "A2"))
        snapshot = await listing.snapshot()
        reporter.check(
            "the shared filter applies to remote entries",
            snapshot.entries.map(\.name) == ["a2.txt"]
        )

        let mismatch = try RemoteFileListing(
            machine: "dev@example.test",
            directory: "/home/dev/docs",
            loader: { _, _ in
                RemoteFileListingResult(directory: "/etc", entries: [record("passwd", kind: .file)])
            }
        )
        do {
            try await mismatch.reload()
            reporter.check("a server result cannot spoof another directory", false)
        } catch RemoteFileListingError.directoryMismatch {
            reporter.check("a server result cannot spoof another directory", true)
        }

        do {
            _ = try RemoteFileListing(
                machine: "dev@example.test",
                directory: "/home/../etc",
                loader: { _, directory in
                    RemoteFileListingResult(directory: directory, entries: [])
                }
            )
            reporter.check("parent components are rejected before listing", false)
        } catch RemoteFileListingError.unsafeDirectory {
            reporter.check("parent components are rejected before listing", true)
        }

        let excessiveRecords = (0...RemoteFileListing.maximumEntries).map {
            record("entry-\($0)", kind: .file)
        }
        let bounded = try RemoteFileListing(
            machine: "dev@example.test",
            directory: "/home/dev/docs",
            loader: { _, directory in
                RemoteFileListingResult(directory: directory, entries: excessiveRecords)
            }
        )
        do {
            try await bounded.reload()
            reporter.check("the remote entry limit is enforced", false)
        } catch RemoteFileListingError.tooManyEntries {
            reporter.check("the remote entry limit is enforced", true)
        }
        reporter.check("an over-limit response does not publish partial entries", await bounded.snapshot().total == 0)
    }

    private static func record(
        _ name: String,
        kind: FileKind,
        size: Int64 = 0
    ) -> RemoteFileRecord {
        RemoteFileRecord(name: name, kind: kind, size: size, modified: .distantPast)
    }
}
