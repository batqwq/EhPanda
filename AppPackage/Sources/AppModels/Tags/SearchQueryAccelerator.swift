import Foundation

public enum SearchAccelerationSurface: Sendable {
    case search
    case detailSearch
    case frontPage
}

public struct SearchAccelerationResult: Equatable, Sendable {
    public init(effectiveKeyword: String, wasAccelerated: Bool) {
        self.effectiveKeyword = effectiveKeyword
        self.wasAccelerated = wasAccelerated
    }

    public let effectiveKeyword: String
    public let wasAccelerated: Bool
}

public enum SearchQueryAccelerator {
    public static let strictMalesOnlyTerm = #"m:"males only$""#
    public static let minimumSearchSpacingSeconds: Double = 3.0
    private static let maximumIncludeTerms = 5
    private static let maximumExcludeTerms = 10
    private static let maximumKeywordLength = 200

    public static func accelerate(
        keyword: String,
        gayMode: GayMode,
        surface: SearchAccelerationSurface,
        isVerifiedList: Bool
    ) -> SearchAccelerationResult {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard gayMode == .strict, isVerifiedList else {
            return SearchAccelerationResult(effectiveKeyword: trimmed, wasAccelerated: false)
        }

        switch surface {
        case .search, .detailSearch, .frontPage:
            break
        }

        let lowered = trimmed.lowercased()
        // Never rewrite complex boolean queries (`OR` / `|`) or explicit conflicting clauses.
        if trimmed.contains("|") || containsStandaloneOR(in: trimmed) {
            return SearchAccelerationResult(effectiveKeyword: trimmed, wasAccelerated: false)
        }
        let conflictingFragments = [
            "males only",
            "yaoi",
            "bara",
            "female:",
            "f:",
            "mixed:",
            "x:",
            "yuri"
        ]
        if conflictingFragments.contains(where: { lowered.contains($0) }) {
            return SearchAccelerationResult(effectiveKeyword: trimmed, wasAccelerated: false)
        }

        let candidate = trimmed.isEmpty
            ? strictMalesOnlyTerm
            : "\(trimmed) \(strictMalesOnlyTerm)"
        guard candidate.count <= maximumKeywordLength else {
            return SearchAccelerationResult(effectiveKeyword: trimmed, wasAccelerated: false)
        }

        let counts = countQueryTerms(in: candidate)
        guard counts.includeCount <= maximumIncludeTerms,
              counts.excludeCount <= maximumExcludeTerms
        else {
            return SearchAccelerationResult(effectiveKeyword: trimmed, wasAccelerated: false)
        }

        return SearchAccelerationResult(effectiveKeyword: candidate, wasAccelerated: true)
    }

    private static func containsStandaloneOR(in keyword: String) -> Bool {
        let tokens = tokenizeTerms(keyword)
        return tokens.contains(where: { $0 == "OR" })
    }

    private static func countQueryTerms(in query: String) -> (includeCount: Int, excludeCount: Int) {
        var includeCount = 0
        var excludeCount = 0
        for token in tokenizeTerms(query) {
            if token == "OR" || token == "|" {
                continue
            }
            if token.hasPrefix("-") {
                excludeCount += 1
            } else {
                includeCount += 1
            }
        }
        return (includeCount: includeCount, excludeCount: excludeCount)
    }

    private static func tokenizeTerms(_ query: String) -> [String] {
        var tokens = [String]()
        var current = ""
        var inQuotes = false
        for character in query {
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
            } else if character.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}
