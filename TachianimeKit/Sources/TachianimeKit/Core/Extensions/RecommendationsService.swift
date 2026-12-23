import Foundation

/// Community recommendations fetched from public AniList (GraphQL) and MyAnimeList (via Jikan v4) endpoints.
/// No authentication is required and every failure degrades to an empty list.
struct RecommendationsService: Sendable {
    private static let anilistEndpoint = "https://graphql.anilist.co"
    private static let jikanEndpoint = "https://api.jikan.moe/v4"

    func community(for anime: Anime) async -> [RecommendationItem] {
        async let anilist = anilistRecommendations(for: anime)
        async let mal = myAnimeListRecommendations(for: anime)
        let (anilistItems, malItems) = await (anilist, mal)
        return anilistItems + malItems
    }

    // MARK: - AniList

    private func anilistRecommendations(for anime: Anime) async -> [RecommendationItem] {
        let variableName: String
        let variableType: String
        var variables: [String: Any] = [:]
        if let anilistId = anime.anilistId, anilistId > 0 {
            variableName = "id"
            variableType = "Int"
            variables["id"] = anilistId
        } else if let malId = anime.malId, malId > 0 {
            variableName = "idMal"
            variableType = "Int"
            variables["idMal"] = malId
        } else {
            let title = anime.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.count >= 2 else { return [] }
            variableName = "search"
            variableType = "String"
            variables["search"] = title
        }

        let query = """
        query ($\(variableName): \(variableType)) {
          Media(\(variableName): $\(variableName), type: ANIME) {
            id
            recommendations(sort: RATING_DESC, perPage: 15) {
              nodes {
                rating
                mediaRecommendation {
                  id
                  title { romaji english }
                  coverImage { large }
                  format
                  episodes
                  averageScore
                  siteUrl
                }
              }
            }
          }
        }
        """

        guard let url = URL(string: Self.anilistEndpoint),
              let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]) else {
            return []
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        guard let data = await Self.perform(request) else { return [] }
        guard let response = try? JSONDecoder().decode(AniListRecommendationsResponse.self, from: data) else { return [] }
        let selfId = response.data?.Media?.id
        let nodes = response.data?.Media?.recommendations?.nodes ?? []

        var seen = Set<Int>()
        var items: [RecommendationItem] = []
        for node in nodes {
            guard let media = node.mediaRecommendation else { continue }
            if let selfId, media.id == selfId { continue }
            guard !seen.contains(media.id) else { continue }
            seen.insert(media.id)

            let title = Self.firstNonEmpty(media.title?.english, media.title?.romaji) ?? "Sans titre"
            var details: [String] = ["Recommandation AniList"]
            if let format = Self.firstNonEmpty(media.format) {
                details.append(Self.formatLabel(format))
            }
            if let episodes = media.episodes, episodes > 0 {
                details.append("\(episodes) ép.")
            }
            if let score = media.averageScore, score > 0 {
                details.append("\(score) %")
            }
            items.append(RecommendationItem(
                id: "anilist-\(media.id)",
                title: title,
                coverURL: media.coverImage?.large,
                subtitle: details.joined(separator: " · "),
                anime: nil,
                remoteId: media.id,
                origin: .anilist
            ))
            if items.count >= 12 { break }
        }
        return items
    }

    // MARK: - MyAnimeList (Jikan)

    private func myAnimeListRecommendations(for anime: Anime) async -> [RecommendationItem] {
        let malId: Int
        if let known = anime.malId, known > 0 {
            malId = known
        } else if let resolved = await resolveMalId(for: anime) {
            malId = resolved
        } else {
            return []
        }
        guard let url = URL(string: "\(Self.jikanEndpoint)/anime/\(malId)/recommendations") else { return [] }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        guard let data = await Self.perform(request) else { return [] }
        guard let response = try? JSONDecoder().decode(JikanRecommendationsResponse.self, from: data) else { return [] }
        let entries = response.data ?? []

        var seen = Set<Int>()
        var items: [RecommendationItem] = []
        for entry in entries {
            guard let media = entry.entry, let remoteId = media.malId, remoteId > 0 else { continue }
            if remoteId == malId { continue }
            guard !seen.contains(remoteId) else { continue }
            seen.insert(remoteId)

            let cover = Self.firstNonEmpty(
                media.images?.webp?.largeImageUrl,
                media.images?.jpg?.largeImageUrl,
                media.images?.webp?.imageUrl,
                media.images?.jpg?.imageUrl
            )
            let title = Self.firstNonEmpty(media.title) ?? "Sans titre"
            var details: [String] = ["Recommandation MyAnimeList"]
            if let votes = entry.votes, votes > 0 {
                details.append("\(votes) vote\(votes > 1 ? "s" : "")")
            }
            items.append(RecommendationItem(
                id: "mal-\(remoteId)",
                title: title,
                coverURL: cover,
                subtitle: details.joined(separator: " · "),
                anime: nil,
                remoteId: remoteId,
                origin: .myanimelist
            ))
            if items.count >= 12 { break }
        }
        return items
    }

    // MARK: - MyAnimeList identifier resolution

    /// Resolves a MyAnimeList identifier through AniList when the source metadata does not provide one.
    private func resolveMalId(for anime: Anime) async -> Int? {
        if let anilistId = anime.anilistId, anilistId > 0 {
            let query = "query ($id: Int) { Media(id: $id, type: ANIME) { idMal } }"
            if let value = await anilistIdMal(query: query, variables: ["id": anilistId]) {
                return value
            }
        }
        let title = anime.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.count >= 2 else { return nil }
        let query = "query ($search: String) { Media(search: $search, type: ANIME) { idMal } }"
        return await anilistIdMal(query: query, variables: ["search": title])
    }

    private func anilistIdMal(query: String, variables: [String: Any]) async -> Int? {
        guard let url = URL(string: Self.anilistEndpoint),
              let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]) else {
            return nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        guard let data = await Self.perform(request),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let object = parsed as? [String: Any],
              let dataDict = object["data"] as? [String: Any],
              let media = dataDict["Media"] as? [String: Any],
              let value = media["idMal"] as? Int, value > 0 else {
            return nil
        }
        return value
    }

    // MARK: - Networking

    private static func perform(_ request: URLRequest) async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func formatLabel(_ raw: String) -> String {
        switch raw.uppercased() {
        case "TV": return "Série TV"
        case "TV_SHORT": return "Format court"
        case "MOVIE": return "Film"
        case "SPECIAL": return "Spécial"
        case "OVA": return "OVA"
        case "ONA": return "ONA"
        case "MUSIC": return "Clip musical"
        default: return raw.capitalized
        }
    }
}

// MARK: - Codable responses

private struct AniListRecommendationsResponse: Decodable {
    struct DataPart: Decodable {
        let Media: MediaPart?
    }

    struct MediaPart: Decodable {
        let id: Int?
        let recommendations: RecommendationsPart?
    }

    struct RecommendationsPart: Decodable {
        let nodes: [Node]?
    }

    struct Node: Decodable {
        let rating: Int?
        let mediaRecommendation: RecommendedMedia?
    }

    struct RecommendedMedia: Decodable {
        let id: Int
        let title: TitlePart?
        let coverImage: CoverPart?
        let format: String?
        let episodes: Int?
        let averageScore: Int?
    }

    struct TitlePart: Decodable {
        let romaji: String?
        let english: String?
    }

    struct CoverPart: Decodable {
        let large: String?
    }

    let data: DataPart?
}

private struct JikanRecommendationsResponse: Decodable {
    struct Item: Decodable {
        let entry: Entry?
        let votes: Int?
    }

    struct Entry: Decodable {
        let malId: Int?
        let title: String?
        let images: Images?

        enum CodingKeys: String, CodingKey {
            case malId = "mal_id"
            case title
            case images
        }
    }

    struct Images: Decodable {
        let jpg: ImageURLs?
        let webp: ImageURLs?
    }

    struct ImageURLs: Decodable {
        let imageUrl: String?
        let largeImageUrl: String?

        enum CodingKeys: String, CodingKey {
            case imageUrl = "image_url"
            case largeImageUrl = "large_image_url"
        }
    }

    let data: [Item]?
}

