import Foundation

/// Fuzzy title matching used by mass migration and merge suggestions.
/// Comparison is case, diacritic and punctuation insensitive.
enum TitleMatcher {
    /// Lowercases, removes diacritics and replaces every non alphanumeric character with a single space.
    static func normalize(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let allowed = CharacterSet.alphanumerics
        var result = ""
        var lastWasSpace = true
        for character in folded {
            if character.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                result.append(character)
                lastWasSpace = false
            } else if !lastWasSpace {
                result.append(" ")
                lastWasSpace = true
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    static func tokens(_ title: String) -> Set<String> {
        Set(normalize(title).split(separator: " ").map(String.init).filter { !$0.isEmpty })
    }

    /// Returns a confidence score between 0 and 1.
    static func similarity(_ first: String, _ second: String) -> Double {
        let a = normalize(first)
        let b = normalize(second)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }

        let tokensA = tokens(first)
        let tokensB = tokens(second)
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        let jaccard = union > 0 ? Double(intersection) / Double(union) : 0
        let tokenContainment = Double(intersection) / Double(max(1, min(tokensA.count, tokensB.count)))
        let edit = normalizedLevenshtein(a, b)

        var score = 0.40 * jaccard + 0.25 * tokenContainment + 0.35 * edit

        let shorter = min(a.count, b.count)
        if shorter >= 3, a.contains(b) || b.contains(a) {
            let ratio = Double(shorter) / Double(max(a.count, b.count))
            score = max(score, 0.6 + 0.35 * ratio)
        }
        return min(1, max(0, score))
    }

    static func similarity(_ anime: Anime, _ other: Anime) -> Double {
        var best = similarity(anime.title, other.title)
        for candidate in other.alternativeTitles {
            best = max(best, similarity(anime.title, candidate))
        }
        for candidate in anime.alternativeTitles {
            best = max(best, similarity(candidate, other.title))
        }
        return best
    }

    /// Picks the best candidate for a title among source search results.
    static func bestMatch(for title: String, in candidates: [AnimeDTO]) -> (dto: AnimeDTO, score: Double)? {
        var best: (dto: AnimeDTO, score: Double)?
        for candidate in candidates {
            var score = similarity(title, candidate.title)
            for alternative in candidate.alternativeTitles {
                score = max(score, similarity(title, alternative))
            }
            if score > (best?.score ?? -1) {
                best = (candidate, score)
            }
        }
        return best
    }

    /// 1 - (levenshtein distance / longest length), on Characters.
    static func normalizedLevenshtein(_ a: String, _ b: String) -> Double {
        let left = Array(a)
        let right = Array(b)
        let maxLength = max(left.count, right.count)
        guard maxLength > 0 else { return 1 }
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        let distance = levenshtein(left, right)
        return max(0, 1 - Double(distance) / Double(maxLength))
    }

    static func levenshtein(_ left: [Character], _ right: [Character]) -> Int {
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        var current = Array(repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}
