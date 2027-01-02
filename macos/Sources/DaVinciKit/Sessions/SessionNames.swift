import Foundation

/// Stable, human-readable names for daemon sessions.
///
/// A session is a daemon tab. Its name is chosen once from a fixed word list
/// and stored against the daemon tab id, so the same session keeps its name
/// across relaunches. Names are unique within the app, lowercase ASCII letters
/// with single hyphens between words, which also makes them safe to show
/// without quoting.
public enum SessionNames {
    public static let candidates: [String] = [
        "andromeda", "orion", "lyra", "vega", "altair",
        "rigel", "sirius", "auriga", "cygnus", "draco",
        "phoenix", "hercules", "perseus", "carina", "corvus",
        "dorado", "gemini", "hydra", "indus", "leo",
        "libra", "lupus", "mensa", "norma", "octans",
        "pavo", "pictor", "sagitta", "scorpius", "serpens",
        "taurus", "tucana", "vela", "virgo", "volans",
        "vulpecula", "aquila", "aries", "bootes", "cancer",
        "antlia", "apus", "ara", "caelum", "camelopardalis",
        "capricornus", "cassiopeia", "centaurus", "cepheus", "cetus",
        "chamaeleon", "circinus", "columba", "crater", "crux",
        "delphinus", "equuleus", "fornax", "grus", "horologium",
        "lacerta", "lepus", "lynx", "microscopium", "monoceros",
        "musca", "ophiuchus", "puppis", "pyxis", "reticulum",
        "sculptor", "scutum", "sextans", "telescopium", "triangulum",
        "aquarius", "sagittarius", "achernar", "acrux", "adhara",
        "aldebaran", "algol", "alnilam", "alnitak", "alphard",
        "alphecca", "alpheratz", "antares", "arcturus", "bellatrix",
        "betelgeuse", "canopus", "capella", "castor", "deneb",
        "denebola", "dubhe", "electra", "fomalhaut", "hadar",
        "hamal", "markab", "menkar", "mintaka", "mirach",
        "mirfak", "mizar", "polaris", "pollux", "procyon",
        "proxima", "rasalgethi", "rasalhague", "regulus", "sadr",
        "saiph", "schedar", "shaula", "sheliak", "spica",
        "tarazed", "taygeta", "thuban", "unukalhai", "vindemiatrix",
        "wasat", "wezen", "zubenelgenubi", "zubeneschamali", "maia",
        "merope", "alcyone", "pleione", "asterope", "celaeno",
        "alcor", "mira", "algieba", "algenib", "aludra",
        "ankaa", "titan", "triton", "charon", "phobos",
        "deimos", "europa", "ganymede", "callisto", "enceladus",
        "mimas", "tethys", "dione", "rhea", "iapetus",
        "phoebe", "ariel", "umbriel", "titania", "oberon",
        "miranda", "proteus", "nereid", "chiron", "ceres",
        "eris", "haumea", "makemake", "sedna", "orcus",
        "quaoar", "varuna", "ixion", "salacia", "pluto",
        "mercury", "venus", "mars", "jupiter", "saturn",
        "uranus", "neptune", "luna", "helios", "selene",
        "eos", "nyx", "vesta", "pallas", "juno",
        "hygiea", "eunomia", "iris", "flora", "metis",
        "themis", "daphne", "camilla", "urania", "calliope",
        "clio", "erato", "euterpe", "melpomene", "polyhymnia",
        "terpsichore", "thalia",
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
                return "Use lowercase letters and single hyphens only."
            case .notUnique:
                return "That name is already in use."
            }
        }
    }

    /// The first 40 candidates are the original list. Keep them first so a
    /// legacy suffixed name from an older build can still be recognized.
    private static let legacyCandidateCount = 40

    /// The name saved for this daemon tab, if it is still valid. Legacy names
    /// that grew a single-letter suffix (`andromedak`) return nil so the next
    /// resolution stores one of the newer names instead.
    public static func storedName(for tabID: String) -> String? {
        guard let value = UserDefaults.standard.string(forKey: key(for: tabID)),
              case .success(let name) = validate(value, taken: []),
              !isLegacySuffixedName(name)
        else { return nil }
        return name
    }

    private static func isLegacySuffixedName(_ name: String) -> Bool {
        guard !candidates.contains(name),
              let suffix = name.last,
              suffix.isASCII, suffix.isLetter, suffix.isLowercase
        else { return false }
        let prefix = String(name.dropLast())
        return candidates.prefix(legacyCandidateCount).contains(prefix)
    }

    /// The stored name when it is free, otherwise the first unused candidate.
    /// Once every single name is in use, pairs of names joined by a hyphen
    /// are tried before any suffix. The chosen value is persisted for this tab.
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
        guard isLowercaseName(name) else { return .failure(.notLetters) }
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
        // Every single name is in use. Pair two names with a hyphen instead
        // of growing one name into a train of suffix letters.
        for first in candidates {
            for second in candidates where second != first {
                let name = "\(first)-\(second)"
                if !taken.contains(name) { return name }
            }
        }
        // More sessions than pairs is practically impossible; still keep a
        // deterministic fallback for the caller.
        return "session"
    }

    private static func isLowercaseName(_ name: String) -> Bool {
        let words = name.split(separator: "-", omittingEmptySubsequences: false)
        guard !words.isEmpty else { return false }
        return words.allSatisfy { word in
            !word.isEmpty && word.allSatisfy(isLowercaseASCII)
        }
    }

    private static func isLowercaseASCII(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1
        else { return false }
        return scalar.value >= 97 && scalar.value <= 122
    }
}
