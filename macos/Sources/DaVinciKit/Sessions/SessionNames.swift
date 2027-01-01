import Foundation

/// Stable, human-readable names for daemon sessions.
///
/// A session starts with one daemon tab. Its name is chosen from a fixed list
/// and stored against the daemon tab id, so the same session keeps its name
/// across relaunches. Names are unique within the app, one lowercase word and
/// letters only, which also makes them safe to show without quoting.
public enum SessionNames {
    // The first tab supplies the stable group key even if it closes first.
    // Existing tabs without a mapping remain independent named sessions.
    static func group(for tabID: String) -> String {
        UserDefaults.standard.string(forKey: "session.group." + tabID) ?? tabID
    }

    static func assign(_ tabID: String, to group: String) {
        UserDefaults.standard.set(group, forKey: "session.group." + tabID)
    }

    public static let candidates: [String] = [
        "andromeda", "orion", "lyra", "vega", "altair",
        "rigel", "sirius", "auriga", "cygnus", "draco",
        "phoenix", "hercules", "perseus", "carina", "corvus",
        "dorado", "gemini", "hydra", "indus", "leo",
        "libra", "lupus", "mensa", "norma", "octans",
        "pavo", "pictor", "sagitta", "scorpius", "serpens",
        "taurus", "tucana", "vela", "virgo", "volans",
        "vulpecula", "aquila", "aries", "bootes", "cancer",
    ]

    public enum NameError: Error, Equatable {
        case noSession
        case empty
        case notOneWord
        case notLowercase
        case notLetters
        case notUnique

        public var message: String {
            switch self {
            case .noSession:
                return "No session is open."
            case .empty:
                return "Type a name."
            case .notOneWord:
                return "Use one word with no spaces."
            case .notLowercase:
                return "Use lowercase letters only."
            case .notLetters:
                return "Use letters only, with no numbers or punctuation."
            case .notUnique:
                return "That name is already in use."
            }
        }
    }

    /// The name saved for this daemon tab, if it is still valid.
    public static func storedName(for tabID: String) -> String? {
        guard let value = UserDefaults.standard.string(forKey: key(for: tabID)),
              case .success(let name) = validate(value, taken: [])
        else { return nil }
        return name
    }

    /// The stored name when it is free, otherwise the first unused candidate.
    /// The chosen value is persisted for this tab.
    public static func name(for tabID: String, taken: Set<String>) -> String {
        if let stored = storedName(for: tabID), !taken.contains(stored) {
            return stored
        }
        let name = firstUnused(taken)
        store(name, for: tabID)
        return name
    }

    /// Validate a user rename and persist it when it succeeds.
    public static func rename(
        _ raw: String,
        for tabID: String,
        taken: Set<String>
    ) -> Result<String, NameError> {
        switch validate(raw, taken: taken) {
        case let .success(name):
            store(name, for: tabID)
            return .success(name)
        case let .failure(error):
            return .failure(error)
        }
    }

    public static func validate(
        _ raw: String,
        taken: Set<String>
    ) -> Result<String, NameError> {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.empty) }
        guard !name.contains(where: \.isWhitespace) else { return .failure(.notOneWord) }
        guard name == name.lowercased() else { return .failure(.notLowercase) }
        guard name.allSatisfy(isLowercaseASCII) else { return .failure(.notLetters) }
        guard !taken.contains(name) else { return .failure(.notUnique) }
        return .success(name)
    }

    public static func key(for tabID: String) -> String {
        "davinci.session.name.\(tabID)"
    }

    private static func store(_ name: String, for tabID: String) {
        UserDefaults.standard.set(name, forKey: key(for: tabID))
    }

    private static func firstUnused(_ taken: Set<String>) -> String {
        if let name = candidates.first(where: { !taken.contains($0) }) {
            return name
        }
        // More sessions than names is unlikely, but a name must still be
        // unique and letters only. Suffix the words with a letter.
        let suffixes = (UnicodeScalar("a").value...UnicodeScalar("z").value)
            .compactMap(UnicodeScalar.init)
        for word in candidates {
            for suffix in suffixes {
                let name = word + String(Character(suffix))
                if !taken.contains(name) { return name }
            }
        }
        return "session"
    }

    private static func isLowercaseASCII(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1
        else { return false }
        return scalar.value >= 97 && scalar.value <= 122
    }
}
