import Foundation

struct AniListClient: TrackerClient {
    let service: TrackerService = .anilist

    private static let apiURL = URL(string: "https://graphql.anilist.co")!
    private static let authorizeURL = "https://anilist.co/api/v2/oauth/authorize"

    // MARK: OAuth

    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest {
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.anilist)
        }
        let url = URL(string: Self.authorizeURL)!.appendingTrackerQuery([
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "token")
        ])
        return TrackerOAuthRequest(url: url, codeVerifier: nil, state: nil)
    }

    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let callback = TrackerCallback.parameters(from: callbackURL)
        try TrackerAuthSupport.oauthError(from: callback, tracker: .anilist)
        guard let token = callback["access_token"], !token.isEmpty else {
            throw TrackerError.invalidResponse
        }
        let expiresIn = callback["expires_in"].flatMap(Double.init) ?? 31_536_000
        return TrackerAccount(
            tracker: .anilist,
            accessToken: token,
            expiresAt: Date().addingTimeInterval(expiresIn)
        )
    }

    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        // AniList tokens are long-lived and cannot be refreshed: a new login is required once expired.
        if let expiresAt = account.expiresAt, expiresAt < Date().addingTimeInterval(60) {
            throw TrackerError.notAuthenticated(.anilist)
        }
        return account
    }

    // MARK: GraphQL transport

    private func graphQL(query: String, variables: [String: Any] = [:], token: String?) async throws -> [String: Any] {
        var payload: [String: Any] = ["query": query]
        if !variables.isEmpty { payload["variables"] = variables }
        var headers = ["Content-Type": "application/json", "Accept": "application/json"]
        if let token, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        let body = try TrackerHTTP.jsonData(payload)
        let request = TrackerHTTP.request(url: Self.apiURL, method: "POST", headers: headers, body: body)
        let (data, _) = try await TrackerHTTP.send(request)
        let object = try TrackerHTTP.jsonObject(from: data)
        if let errors = object.trArray("errors"), !errors.isEmpty {
            let messages = errors.compactMap { item -> String? in
                guard let dictionary = item as? [String: Any] else { return nil }
                return dictionary.trString("message")
            }
            let status = (errors.first as? [String: Any])?.trInt("status") ?? 400
            throw TrackerAPIFailure(statusCode: status, message: messages.isEmpty ? "Erreur GraphQL AniList" : messages.joined(separator: " · "))
        }
        return object
    }

    // MARK: Profile

    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let query = "query { Viewer { id name avatar { large medium } } }"
        let object = try await graphQL(query: query, token: account.accessToken)
        guard let data = object.trDict("data"), let viewer = data.trDict("Viewer") else {
            throw TrackerError.invalidResponse
        }
        var updated = account
        updated.remoteUserId = viewer.trInt("id").map { String($0) } ?? viewer.trString("id")
        updated.username = viewer.trString("name")
        if let avatar = viewer.trDict("avatar") {
            updated.avatarURL = avatar.trString("large") ?? avatar.trString("medium")
        }
        return updated
    }

    // MARK: Search

    func search(query searchText: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult] {
        let gql = """
        query ($search: String) {
          Page(page: 1, perPage: 10) {
            media(search: $search, type: ANIME) {
              id
              idMal
              title { romaji english native userPreferred }
              coverImage { large medium }
              episodes
              format
              startDate { year }
              description(asHtml: false)
            }
          }
        }
        """
        let object = try await graphQL(query: gql, variables: ["search": searchText], token: account?.accessToken)
        guard let data = object.trDict("data"), let page = data.trDict("Page"), let media = page.trArray("media") else {
            return []
        }
        return media.compactMap { item -> RemoteTrackerResult? in
            guard let dict = item as? [String: Any], let id = dict.trInt("id") else { return nil }
            let titleDict = dict.trDict("title") ?? [:]
            let title = titleDict.trString("userPreferred")
                ?? titleDict.trString("romaji")
                ?? titleDict.trString("english")
                ?? titleDict.trString("native")
                ?? "Sans titre"
            let cover = dict.trDict("coverImage") ?? [:]
            let coverURL = cover.trString("large") ?? cover.trString("medium")
            let year = (dict.trDict("startDate") ?? [:]).trInt("year")
            let synopsis = TrackerAuthSupport.nonEmpty(dict.trString("description")).map { raw in
                raw
                    .replacingOccurrences(of: "<br>", with: "\n")
                    .replacingOccurrences(of: "<br/>", with: "\n")
                    .replacingOccurrences(of: "<br />", with: "\n")
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return RemoteTrackerResult(
                remoteId: String(id),
                title: title,
                coverURL: coverURL,
                episodes: dict.trInt("episodes"),
                format: dict.trString("format"),
                year: year,
                synopsis: TrackerAuthSupport.nonEmpty(synopsis)
            )
        }
    }

    // MARK: Push / pull

    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        guard let mediaId = Int(link.remoteId) else {
            throw TrackerAPIFailure(statusCode: 400, message: "Identifiant AniList invalide : \(link.remoteId)")
        }
        let gql = """
        mutation ($mediaId: Int, $status: MediaListStatus, $progress: Int, $scoreRaw: Int, $startedAt: FuzzyDateInput, $completedAt: FuzzyDateInput) {
          SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress, scoreRaw: $scoreRaw, startedAt: $startedAt, completedAt: $completedAt) {
            id
            status
            progress
            score(format: POINT_100)
            startedAt { year month day }
            completedAt { year month day }
          }
        }
        """
        // `scoreRaw` is always on the 0...100 scale, regardless of the user's AniList score format.
        var variables: [String: Any] = [
            "mediaId": mediaId,
            "status": Self.anilistStatus(link.status),
            "progress": max(0, link.progress),
            "scoreRaw": Int(min(max(link.score, 0), 100).rounded())
        ]
        if let startedAt = Self.fuzzyDate(link.startDate) {
            variables["startedAt"] = startedAt
        }
        if let completedAt = Self.fuzzyDate(link.finishDate) {
            variables["completedAt"] = completedAt
        }
        let object = try await graphQL(query: gql, variables: variables, token: account.accessToken)
        guard let data = object.trDict("data"), let entry = data.trDict("SaveMediaListEntry") else {
            return nil
        }
        return Self.parseEntry(entry, remoteId: link.remoteId)
    }

    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        guard let mediaId = Int(remoteId) else {
            throw TrackerAPIFailure(statusCode: 400, message: "Identifiant AniList invalide : \(remoteId)")
        }
        let gql = """
        query ($id: Int) {
          Media(id: $id) {
            episodes
            mediaListEntry {
              id
              status
              progress
              score(format: POINT_100)
              startedAt { year month day }
              completedAt { year month day }
            }
          }
        }
        """
        let object = try await graphQL(query: gql, variables: ["id": mediaId], token: account.accessToken)
        guard let data = object.trDict("data"), let media = data.trDict("Media") else { return nil }
        let total = media.trInt("episodes")
        guard let entry = media.trDict("mediaListEntry"), !(entry.isEmpty) else { return nil }
        var parsed = Self.parseEntry(entry, remoteId: remoteId)
        parsed.totalEpisodes = total
        return parsed
    }

    // MARK: Mapping

    private static func anilistStatus(_ status: TrackerStatus) -> String {
        switch status {
        case .current: return "CURRENT"
        case .planning: return "PLANNING"
        case .completed: return "COMPLETED"
        case .dropped: return "DROPPED"
        case .paused: return "PAUSED"
        case .repeating: return "REPEATING"
        }
    }

    private static func localStatus(_ raw: String?) -> TrackerStatus {
        switch (raw ?? "").uppercased() {
        case "CURRENT": return .current
        case "PLANNING": return .planning
        case "COMPLETED": return .completed
        case "DROPPED": return .dropped
        case "PAUSED": return .paused
        case "REPEATING": return .repeating
        default: return .current
        }
    }

    private static func parseEntry(_ entry: [String: Any], remoteId: String) -> TrackerRemoteEntry {
        TrackerRemoteEntry(
            // `entry.id` is the list-entry id; the media id stays the canonical remote identifier.
            remoteId: remoteId,
            status: localStatus(entry.trString("status")),
            score: min(max(entry.trDouble("score") ?? 0, 0), 100),
            progress: max(0, entry.trInt("progress") ?? 0),
            totalEpisodes: nil,
            startDate: parseFuzzyDate(entry.trDict("startedAt")),
            finishDate: parseFuzzyDate(entry.trDict("completedAt"))
        )
    }

    private static func parseFuzzyDate(_ dictionary: [String: Any]?) -> Date? {
        // AniList fuzzy dates may only carry a year (month/day are nullable).
        guard let dictionary, let year = dictionary.trInt("year"), year > 0 else { return nil }
        let month = min(max(dictionary.trInt("month") ?? 1, 1), 12)
        let day = min(max(dictionary.trInt("day") ?? 1, 1), 31)
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = year
        components.month = month
        components.day = day
        return components.date
    }

    private static func fuzzyDate(_ date: Date?) -> [String: Int]? {
        guard let date else { return nil }
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        return ["year": year, "month": month, "day": day]
    }
}
