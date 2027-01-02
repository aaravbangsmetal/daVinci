@testable import DaVinciKit
import Foundation
import WebKit

/// Stands in for WebKit's data removal, so the checks can refuse it, count it
/// and act while it is suspended.
@MainActor
final class FakeWebsiteDataRemover {
    struct Refused: Error {}

    var removed: [UUID] = []
    var refuses = false
    var whileRemoving: (@MainActor () async throws -> Void)?

    func remove(_ id: UUID) async throws {
        try await whileRemoving?()
        if refuses { throw Refused() }
        removed.append(id)
    }
}

@MainActor
enum BrowserProfileStoreChecks {
    /// What one store call did. Both fields are nil when it timed out.
    private struct Attempt<Value: Sendable>: Sendable {
        var value: Value?
        var failure: BrowserProfileError?
    }

    static func run(_ check: (String, Bool) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("davinci-browser-profiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        crudChecks(directory, check)
        nameChecks(directory, check)
        limitChecks(directory, check)
        removalChecks(directory, check)
        damagedFileChecks(directory, check)
        saveFailureChecks(directory, check)
        webKitChecks(directory, check)
    }

    private static func makeStore(
        _ directory: URL,
        _ name: String,
        remover: FakeWebsiteDataRemover = FakeWebsiteDataRemover()
    ) -> (store: BrowserProfileStore, file: URL) {
        let file = directory.appendingPathComponent("\(name).json")
        return (BrowserProfileStore(fileURL: file) { try await remover.remove($0) }, file)
    }

    /// The one bridge from these synchronous checks to the store's actor.
    private static func attempt<Value: Sendable>(
        _ body: @escaping @MainActor () async throws -> Value
    ) -> Attempt<Value> {
        runMainTask { () async -> Attempt<Value> in
            do {
                return Attempt(value: try await body(), failure: nil)
            } catch {
                return Attempt(value: nil, failure: error as? BrowserProfileError ?? .dataRemovalFailed)
            }
        } ?? Attempt(value: nil, failure: nil)
    }

    private static func names(_ store: BrowserProfileStore) -> [String]? {
        attempt { try await store.list().map(\.name) }.value
    }

    private static func create(_ store: BrowserProfileStore, _ name: String) -> Attempt<BrowserProfile> {
        attempt { try await store.create(name: name) }
    }

    private static func rename(_ store: BrowserProfileStore, _ id: UUID, _ name: String) -> Attempt<BrowserProfile> {
        attempt { try await store.rename(id, to: name) }
    }

    private static func remove(_ store: BrowserProfileStore, _ id: UUID) -> Attempt<Bool> {
        attempt {
            try await store.remove(id)
            return true
        }
    }

    // MARK: - create, rename, reload

    private static func crudChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let (store, file) = makeStore(directory, "crud")
        check("browser profile: a missing file is an empty list", names(store) == [])

        let work = create(store, "  Work \n").value
        check("browser profile: create trims the name", work?.name == "Work")
        let play = create(store, "Play").value
        check("browser profile: each profile has its own id", work != nil && work?.id != play?.id)
        check("browser profile: list keeps creation order", names(store) == ["Work", "Play"])

        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? Int
        check("browser profile: the file is private to the person", mode == 0o600)

        check(
            "browser profile: a new store reads the same profiles and ids",
            attempt { try await BrowserProfileStore(fileURL: file).list() }.value == [work, play].compactMap { $0 }
        )

        if let work {
            check(
                "browser profile: rename keeps the id and trims the name",
                rename(store, work.id, " Job ").value == BrowserProfile(id: work.id, name: "Job")
            )
            check(
                "browser profile: a rename is saved",
                names(BrowserProfileStore(fileURL: file)) == ["Job", "Play"]
            )
            check(
                "browser profile: a profile can change the case of its own name",
                rename(store, work.id, "JOB").value?.name == "JOB"
            )
        } else {
            check("browser profile: the rename checks could create a profile", false)
        }

        let unknown = UUID()
        check(
            "browser profile: renaming an unknown id is not found",
            rename(store, unknown, "Other").failure == .notFound
        )
        let remover = FakeWebsiteDataRemover()
        let (fresh, _) = makeStore(directory, "unknown", remover: remover)
        check(
            "browser profile: removing an unknown id is not found and asks WebKit for nothing",
            remove(fresh, unknown).failure == .notFound && remover.removed.isEmpty
        )
    }

    // MARK: - names

    private static func nameChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let (store, _) = makeStore(directory, "names")
        let invalid = [
            "", "   \n\t ", "a\tb", "a\nb", "a\u{0}b", "a\u{7F}b",
            "a\u{202E}b", "a\u{200B}b", "a\u{2028}b", "a\u{2029}b",
            String(repeating: "a", count: BrowserProfileStore.maxNameBytes + 1),
            String(repeating: "\u{20AC}", count: 86),
        ]
        check(
            "browser profile: empty, control, bidi, zero-width, line-break and oversized names are invalid",
            invalid.allSatisfy { create(store, $0).failure == .invalidName }
        )
        check("browser profile: an invalid name adds nothing", names(store) == [])

        check(
            "browser profile: a name of exactly 256 bytes is valid",
            create(store, String(repeating: "a", count: BrowserProfileStore.maxNameBytes)).value != nil
        )
        check(
            "browser profile: the limit counts bytes, not characters",
            create(store, String(repeating: "\u{20AC}", count: 85)).value != nil
        )

        _ = create(store, "Work")
        check(
            "browser profile: names are unique regardless of case",
            create(store, "wORK").failure == .duplicateName
        )
        guard let other = create(store, "Other").value else {
            check("browser profile: the rename check could create a profile", false)
            return
        }
        check(
            "browser profile: a rename cannot take another profile's name",
            rename(store, other.id, " work ").failure == .duplicateName
        )
        check(
            "browser profile: a rejected rename keeps the old name",
            names(store)?.contains("Other") == true
        )
        check(
            "browser profile: an invalid rename is refused",
            rename(store, other.id, "a\u{202E}b").failure == .invalidName
        )
    }

    // MARK: - limit

    private static func limitChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let (store, file) = makeStore(directory, "limit")
        var created = 0
        for index in 0..<BrowserProfileStore.maxProfiles {
            if create(store, "P\(index)").value != nil { created += 1 }
        }
        check("browser profile: the limit allows 64 profiles", created == BrowserProfileStore.maxProfiles)
        check(
            "browser profile: one more than the limit is refused",
            create(store, "One too many").failure == .limitReached
        )
        check(
            "browser profile: a refused profile is not saved",
            names(BrowserProfileStore(fileURL: file))?.count == BrowserProfileStore.maxProfiles
        )
    }

    // MARK: - remove

    private static func removalChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let remover = FakeWebsiteDataRemover()
        let (store, file) = makeStore(directory, "remove", remover: remover)
        guard create(store, "Keep").value != nil,
              let drop = create(store, "Drop").value
        else {
            check("browser profile: the removal checks could create profiles", false)
            return
        }

        remover.refuses = true
        check(
            "browser profile: a refusal from WebKit is a data removal failure",
            remove(store, drop.id).failure == .dataRemovalFailed
        )
        check(
            "browser profile: a refused removal keeps the entry in the file",
            names(store) == ["Keep", "Drop"] && names(BrowserProfileStore(fileURL: file)) == ["Keep", "Drop"]
        )

        remover.refuses = false
        check("browser profile: the removal can be retried", remove(store, drop.id).value == true)
        check("browser profile: removal asks WebKit to delete that profile's data", remover.removed == [drop.id])
        check(
            "browser profile: removal deletes the entry in the file",
            names(store) == ["Keep"] && names(BrowserProfileStore(fileURL: file)) == ["Keep"]
        )

        // A create that lands while WebKit is still deleting must survive.
        let racing = FakeWebsiteDataRemover()
        let (raced, racedFile) = makeStore(directory, "race", remover: racing)
        guard let first = create(raced, "First").value else {
            check("browser profile: the race check could create a profile", false)
            return
        }
        racing.whileRemoving = {
            _ = try await raced.create(name: "Concurrent")
            _ = try await raced.rename(first.id, to: "Renamed")
        }
        check(
            "browser profile: removal finishes after a concurrent change",
            remove(raced, first.id).value == true
        )
        check(
            "browser profile: a create during removal is not lost",
            names(raced) == ["Concurrent"] && names(BrowserProfileStore(fileURL: racedFile)) == ["Concurrent"]
        )
    }

    // MARK: - damaged files

    private static func damagedFileChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let newer = Data(#"{"version":2,"profiles":[{"id":"\#(UUID().uuidString)","name":"Future"}],"extra":1}"#.utf8)
        let files: [(String, Data)] = [
            ("corrupt", Data("not json".utf8)),
            ("newer", newer),
            ("wrong shape", Data(#"{"version":1,"profiles":"none"}"#.utf8)),
        ]
        for (label, bytes) in files {
            let file = directory.appendingPathComponent("\(label.replacingOccurrences(of: " ", with: "-")).json")
            try? bytes.write(to: file)
            let remover = FakeWebsiteDataRemover()
            let store = BrowserProfileStore(fileURL: file) { try await remover.remove($0) }
            check("browser profile: a \(label) file cannot be listed", attempt { try await store.list() }.failure == .unreadable)
            check(
                "browser profile: a \(label) file is refused by create, rename and remove and left as it is",
                refusesAndKeeps(store, remover, file, bytes)
            )
        }

        // The file turns corrupt while the app runs, after a good save.
        let remover = FakeWebsiteDataRemover()
        let (store, file) = makeStore(directory, "turns-corrupt", remover: remover)
        guard let profile = create(store, "Before").value else {
            check("browser profile: the corruption check could create a profile", false)
            return
        }
        let corrupt = Data("edited by hand".utf8)
        try? corrupt.write(to: file)
        check(
            "browser profile: a file that turns corrupt is refused by create, rename and remove and left as it is",
            refusesAndKeeps(store, remover, file, corrupt, existing: profile.id)
        )
    }

    /// Every change is refused as unreadable, WebKit is not asked to delete
    /// anything, and the file keeps its bytes.
    private static func refusesAndKeeps(
        _ store: BrowserProfileStore,
        _ remover: FakeWebsiteDataRemover,
        _ file: URL,
        _ bytes: Data,
        existing: UUID = UUID()
    ) -> Bool {
        create(store, "New").failure == .unreadable
            && rename(store, existing, "New").failure == .unreadable
            && remove(store, existing).failure == .unreadable
            && remover.removed.isEmpty
            && (try? Data(contentsOf: file)) == bytes
    }

    // MARK: - failed saves

    private static func saveFailureChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        // The parent of the file is a regular file, so the save cannot happen.
        let blocker = directory.appendingPathComponent("blocker")
        try? Data().write(to: blocker)
        let blocked = BrowserProfileStore(fileURL: blocker.appendingPathComponent("profiles.json"))
        check(
            "browser profile: a failed save is reported and adds nothing",
            create(blocked, "Lost").failure == .saveFailed && names(blocked) == []
        )

        // A read-only folder lets the file be read but not replaced.
        let folder = directory.appendingPathComponent("read-only", isDirectory: true)
        let remover = FakeWebsiteDataRemover()
        let (store, file) = makeStore(folder, "profiles", remover: remover)
        guard let profile = create(store, "Stays").value else {
            check("browser profile: the save failure check could create a profile", false)
            return
        }
        let before = try? Data(contentsOf: file)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let refused = remove(store, profile.id)
        let renamed = rename(store, profile.id, "Other")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)

        check(
            "browser profile: a failed save after the data is gone is a save failure",
            refused.failure == .saveFailed && remover.removed == [profile.id]
        )
        check("browser profile: a failed rename save is a save failure", renamed.failure == .saveFailed)
        check(
            "browser profile: failed saves leave the file and its entry as they were",
            (try? Data(contentsOf: file)) == before && names(store) == ["Stays"]
        )
    }

    // MARK: - WebKit

    /// Calls the real `WKWebsiteDataStore.remove(forIdentifier:)`.
    private static func webKitChecks(_ directory: URL, _ check: (String, Bool) -> Void) {
        let store = BrowserProfileStore(fileURL: directory.appendingPathComponent("webkit.json"))
        guard let unused = create(store, "Unused").value,
              let opened = create(store, "Opened").value
        else {
            check("browser profile: the WebKit check could create profiles", false)
            return
        }
        check(
            "browser profile: WebKit removes a profile that no pane ever used",
            remove(store, unused.id).value == true && names(store) == ["Opened"]
        )
        autoreleasepool {
            _ = WKWebsiteDataStore(forIdentifier: opened.id)
        }
        // WebKit tears a released store down later and refuses until then.
        let removed = pumpUntil(timeout: 10) { remove(store, opened.id).value == true }
        check(
            "browser profile: WebKit removes a profile after its data store is released",
            removed && names(store) == []
        )
    }
}
