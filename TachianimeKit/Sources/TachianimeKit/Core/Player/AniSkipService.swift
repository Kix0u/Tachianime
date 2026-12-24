import Foundation

enum AniSkipError: LocalizedError {
    case invalidURL
    case http(Int)
    case decoding

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Adresse AniSkip invalide."
        case let .http(code): return "AniSkip a répondu avec le code \(code)."
        case .decoding: return "Réponse AniSkip illisible."
        }
    }
}

/// Fetches opening / ending / recap intervals from the public AniSkip API and resolves MAL identifiers.
enum AniSkipService {
    private static let primaryHost = "https://api.aniskip.com"
    private static let mirrorHost = "https://api.skip.times"

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Tachianime/1.0 (iOS)",
            "Accept": "application/json"
        ]
        return URLSession(configuration: configuration)
    }()

    /// Fetches skip times for one episode of a MAL anime.
    /// The `api.aniskip.com` host is queried first; the alternative `api.skip.times` host is used as a silent fallback.
    static func fetchSkipTimes(malId: Int, episodeNumber: Double, episodeLength: Double = 0) async throws -> [SkipInterval] {
        guard malId > 0, episodeNumber >= 0, episodeNumber.isFinite else { return [] }
        do {
            return try await requestSkipTimes(
                host: primaryHost,
                malId: malId,
                episodeNumber: episodeNumber,
                episodeLength: episodeLength
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let primaryError = error
            do {
                return try await requestSkipTimes(
                    host: mirrorHost,
                    malId: malId,
                    episodeNumber: episodeNumber,
                    episodeLength: episodeLength
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if isNotFound(primaryError) || isNotFound(error) { return [] }
                throw primaryError
            }
        }
    }

    // MARK: - Endpoint

    private static func requestSkipTimes(
        host: String,
        malId: Int,
        episodeNumber: Double,
        episodeLength: Double
    ) async throws -> [SkipInterval] {
        let episodeText: String
        if episodeNumber.rounded() == episodeNumber {
            episodeText = String(Int(episodeNumber))
        } else {
            episodeText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), episodeNumber)
        }
        var components = URLComponents(string: "\(host)/v2/skip-times/\(malId)/\(episodeText)")
        var queryItems: [URLQueryItem] = ["op", "ed", "mixed-op", "mixed-ed", "recap"].map {
            URLQueryItem(name: "types[]", value: $0)
        }
        let length = episodeLength.isFinite && episodeLength > 0
            ? String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), episodeLength)
            : "0"
        queryItems.append(URLQueryItem(name: "episodeLength", value: length))
        components?.queryItems = queryItems
        guard let url = components?.url else { throw AniSkipError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ExtensionError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw AniSkipError.decoding }
        if http.statusCode == 404 { throw AniSkipError.http(404) }
        guard (200..<300).contains(http.statusCode) else { throw AniSkipError.http(http.statusCode) }

        guard let decoded = try? JSONDecoder().decode(SkipResponse.self, from: data) else {
            throw AniSkipError.decoding
        }
        guard decoded.found ?? false, let results = decoded.results, !results.isEmpty else { return [] }

        var intervals: [SkipInterval] = []
        for (index, result) in results.enumerated() {
            let rawType = (result.skipType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let kind: SkipInterval.Kind
            switch rawType {
            case "op": kind = .opening
            case "ed": kind = .ending
            case "mixed-op": kind = .mixedOpening
            case "mixed-ed": kind = .mixedEnding
            case "recap": kind = .recap
            default: continue
            }
            guard let interval = result.interval,
                  let start = interval.startTime,
                  let end = interval.endTime,
                  start.isFinite, end.isFinite,
                  start >= 0, end > start + 0.5 else { continue }
            let rawID = result.skipId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let identifier = rawID.isEmpty ? "\(kind.rawValue)-\(index)-\(Int(start))" : rawID
            intervals.append(SkipInterval(id: identifier, kind: kind, startTime: start, endTime: end))
        }
        return intervals.sorted { $0.startTime < $1.startTime }
    }

    private static func isNotFound(_ error: Error) -> Bool {
        if case AniSkipError.http(404) = error { return true }
        return false
    }

    // MARK: - MyAnimeList identifier resolution

    /// Resolves the MyAnimeList identifier of an anime.
    /// Linked tracker identifiers win; then AniList by identifier, a silent Jikan title search,
    /// and finally an AniList title search.
    static func resolveMalId(knownMalIds: [Int], anilistId: Int, title: String) async -> Int? {
        if let known = knownMalIds.first(where: { $0 > 0 }) {
            return known
        }
        if anilistId > 0,
           let malId = await queryAniList(
               query: "query ($id: Int) { Media(id: $id, type: ANIME) { idMal } }",
               variables: ["id": .int(anilistId)]
           ),
           malId > 0 {
            return malId
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let malId = await queryJikan(title: trimmed), malId > 0 {
            return malId
        }
        if let malId = await queryAniList(
            query: "query ($search: String) { Media(search: $search, type: ANIME) { idMal } }",
            variables: ["search": .string(trimmed)]
        ), malId > 0 {
            return malId
        }
        return nil
    }

    /// Resolves the MyAnimeList identifier of an anime from its AniList identifier or its title.
    static func resolveMalId(anilistId: Int, title: String) async -> Int? {
        await resolveMalId(knownMalIds: [], anilistId: anilistId, title: title)
    }

    // MARK: - Jikan lookup

    private static func queryJikan(title: String) async -> Int? {
        var components = URLComponents(string: "https://api.jikan.moe/v4/anime")
        components?.queryItems = [
            URLQueryItem(name: "q", value: title),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let decoded = try JSONDecoder().decode(JikanEnvelope.self, from: data)
            return decoded.data?.first?.malId
        } catch {
            return nil
        }
    }

    // MARK: - AniList lookup

    private static func queryAniList(query: String, variables: [String: JSONValue]) async -> Int? {
        guard let url = URL(string: "https://graphql.anilist.co") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "query": query,
            "variables": variables.mapValues { $0.anyValue }
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let decoded = try JSONDecoder().decode(AniListEnvelope.self, from: data)
            return decoded.data?.Media?.idMal
        } catch {
            return nil
        }
    }

    // MARK: - DTOs

    private struct SkipResponse: Decodable {
        var found: Bool?
        var results: [SkipResult]?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            found = container.flexibleBool(.found)
            results = try? container.decodeIfPresent([SkipResult].self, forKey: .results)
        }

        private enum CodingKeys: String, CodingKey { case found, results }
    }

    private struct SkipResult: Decodable {
        var interval: SkipIntervalDTO?
        var skipType: String?
        var skipId: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            interval = try? container.decodeIfPresent(SkipIntervalDTO.self, forKey: .interval)
            skipType = container.flexibleString(.skipType)
            skipId = container.flexibleString(.skipId)
        }

        private enum CodingKeys: String, CodingKey { case interval, skipType, skipId }
    }

    private struct SkipIntervalDTO: Decodable {
        var startTime: Double?
        var endTime: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            startTime = container.flexibleDouble(.startTime)
            endTime = container.flexibleDouble(.endTime)
        }

        private enum CodingKeys: String, CodingKey { case startTime, endTime }
    }

    private struct JikanEnvelope: Decodable {
        struct Item: Decodable {
            var malId: Int?

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                malId = container.flexibleInt(.malId) ?? container.flexibleInt(.malIdSnake)
            }

            private enum CodingKeys: String, CodingKey {
                case malId
                case malIdSnake = "mal_id"
            }
        }

        var data: [Item]?
    }

    private struct AniListEnvelope: Decodable {
        struct DataPart: Decodable {
            struct Media: Decodable {
                var idMal: Int?
                init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    idMal = container.flexibleInt(.idMal)
                }
                private enum CodingKeys: String, CodingKey { case idMal }
            }
            var Media: Media?
        }
        var data: DataPart?
    }
}
