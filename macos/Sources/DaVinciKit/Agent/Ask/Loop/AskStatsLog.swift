import Foundation

/// The bounded local timing log behind `ask.stats`. Each run appends its
/// key-up, first feedback, first action and done times in milliseconds and the
/// route name. It never holds request text, step text or terminal contents.
public final class AskStatsLog: @unchecked Sendable {
    public static let shared = AskStatsLog()

    public struct Entry: Codable, Sendable, Equatable {
        public let route: String
        public let key_up_ms: Double
        public let first_feedback_ms: Double?
        public let first_action_ms: Double?
        public let done_ms: Double?
        public let at: Double

        public init(
            route: String,
            keyUpMS: Double,
            firstFeedbackMS: Double?,
            firstActionMS: Double?,
            doneMS: Double?,
            at: Double = Date().timeIntervalSince1970
        ) {
            self.route = route
            self.key_up_ms = keyUpMS
            self.first_feedback_ms = firstFeedbackMS
            self.first_action_ms = firstActionMS
            self.done_ms = doneMS
            self.at = at
        }
    }

    public let url: URL
    public let limit: Int
    private let queue = DispatchQueue(label: "davinci.ask.stats")

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("daVinci", isDirectory: true)
            .appendingPathComponent("ask-timings.jsonl")
    }

    public init(url: URL = AskStatsLog.defaultURL(), limit: Int = 500) {
        self.url = url
        self.limit = max(1, limit)
    }

    public func record(
        route: String,
        firstFeedbackMS: Double?,
        firstActionMS: Double?,
        doneMS: Double?
    ) {
        let entry = Entry(
            route: route,
            keyUpMS: 0,
            firstFeedbackMS: firstFeedbackMS,
            firstActionMS: firstActionMS,
            doneMS: doneMS
        )
        let url = self.url
        let limit = self.limit
        queue.async {
            Self.append(entry, to: url, limit: limit)
        }
    }

    /// Runs `body` after every earlier record has been written. Tests use it.
    public func drain() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    public func snapshot() async -> JSONValue {
        let url = self.url
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.summary(Self.read(url)))
            }
        }
    }

    // MARK: File work (always on the queue)

    private static func append(_ entry: Entry, to url: URL, limit: Int) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(entry) else { return }
        data.append(UInt8(ascii: "\n"))
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
        trim(url, limit: limit)
    }

    private static func trim(_ url: URL, limit: Int) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > limit else { return }
        let kept = lines.suffix(limit).joined(separator: "\n") + "\n"
        try? kept.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    private static func read(_ url: URL) -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        var entries: [Entry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let data = line.data(using: .utf8), let entry = try? decoder.decode(Entry.self, from: data) {
                entries.append(entry)
            }
        }
        return entries
    }

    // MARK: Summary

    public static func summary(_ entries: [Entry]) -> JSONValue {
        var byRoute: [String: [Entry]] = [:]
        for entry in entries {
            byRoute[entry.route, default: []].append(entry)
        }
        var routes: [String: JSONValue] = [:]
        for (route, list) in byRoute {
            let feedback = list.compactMap(\.first_feedback_ms)
            let action = list.compactMap(\.first_action_ms)
            let done = list.compactMap(\.done_ms)
            var object: [String: JSONValue] = [
                "count": .number(Double(list.count)),
                "key_up_ms": percentiles(list.map(\.key_up_ms)),
            ]
            if !feedback.isEmpty { object["first_feedback_ms"] = percentiles(feedback) }
            if !action.isEmpty { object["first_action_ms"] = percentiles(action) }
            if !done.isEmpty { object["done_ms"] = percentiles(done) }
            routes[route] = .object(object)
        }
        return .object([
            "routes": .object(routes),
            "count": .number(Double(entries.count)),
        ])
    }

    private static func percentiles(_ values: [Double]) -> JSONValue {
        let sorted = values.sorted()
        func rank(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let index = min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count)).rounded(.up)) - 1))
            return (sorted[index] * 10).rounded() / 10
        }
        return .object([
            "p50": .number(rank(0.50)),
            "p95": .number(rank(0.95)),
        ])
    }
}
