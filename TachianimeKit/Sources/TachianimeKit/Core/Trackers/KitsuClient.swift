import Foundation

struct KitsuClient: TrackerClient {
    let service: TrackerService = .kitsu

    private static let apiBase = "https://kitsu.app/api/edge"
    private static let authorizeURL = "https://kitsu.app/api/oauth/authorize"
    private static let tokenURL = "https://kitsu.app/api/oauth/token"
    private static let jsonAPIMediaType = "application/vnd.api+json"

    // MARK: OAuth (authorization code)

    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest {
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.kitsu)
        }
        let state = TrackerPKCE.randomString(length: 24)
        let url = URL(string: Self.authorizeURL)!.appendingTrackerQuery([
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: service.redirectURI),
            URLQueryItem(name: "state", value: state)
        ])
        return TrackerOAuthRequest(url: url, codeVerifier: nil, state: state)
    }

    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let callback = TrackerCallback.parameters(from: callbackURL)
        try TrackerAuthSupport.oauthError(from: callback, tracker: .kitsu)
        try TrackerAuthSupport.validateState(request: request, callback: callback, tracker: .kitsu)
        guard let code = callback["code"], !code.isEmpty else {
            throw TrackerError.invalidResponse
        }
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.kitsu)
        }
        var form: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientId,
            "redirect_uri": service.redirectURI
        ]
        if let secret = TrackerAuthSupport.nonEmpty(credentials.clientSecret) {
            form["client_secret"] = secret
        }
        let httpRequest = TrackerHTTP.request(
            url: URL(string: Self.tokenURL)!,
            method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: TrackerHTTP.formEncoded(form)
        )
        let (data, _) = try await TrackerHTTP.send(httpRequest)
        return try TrackerAuthSupport.tokenAccount(from: data, tracker: .kitsu)
    }

    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let refreshToken = TrackerAuthSupport.nonEmpty(account.refreshToken),
              let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.notAuthenticated(.kitsu)
        }
        var form: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientId
        ]
        if let secret = TrackerAuthSupport.nonEmpty(credentials.clientSecret) {
            form["client_secret"] = secret
        }
        let httpRequest = TrackerHTTP.request(
            url: URL(string: Self.tokenURL)!,
            method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: TrackerHTTP.formEncoded(form)
        )
        let (data, _) = try await TrackerHTTP.send(httpRequest)
        var refreshed = try TrackerAuthSupport.tokenAccount(from: data, tracker: .kitsu, previous: account)
        if refreshed.refreshToken == nil { refreshed.refreshToken = account.refreshToken }
        return refreshed
    }

    // MARK: Transport

    private func jsonAPIRequest(
        _ path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        token: String?,
        body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        let base = URL(string: Self.apiBase + path)!
        let url = queryItems.isEmpty ? base : base.appendingTrackerQuery(queryItems)
        var headers: [String: String] = ["Accept": Self.jsonAPIMediaType]
        if let token, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        var bodyData: Data?
        if let body {
            headers["Content-Type"] = Self.jsonAPIMediaType
            bodyData = try TrackerHTTP.jsonData(body)
        }
        let request = TrackerHTTP.request(url: url, method: method, headers: headers, body: bodyData)
        let (data, _) = try await TrackerHTTP.send(request)
        if data.isEmpty { return [:] }
        return try TrackerHTTP.jsonObject(from: data)
    }

    // MARK: Profile

    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let object = try await jsonAPIRequest(
            "/users",
            queryItems: [URLQueryItem(name: "filter[self]", value: "true")],
            token: account.accessToken
        )
        guard let dataArray = object.trArray("data"),
              let first = dataArray.first as? [String: Any],
              let id = first.trString("id") else {
            throw TrackerError.invalidResponse
        }
        let attributes = first.trDict("attributes") ?? [:]
        var updated = account
        updated.remoteUserId = id
        updated.username = attributes.trString("name")
        if let avatar = attributes.trDict("avatar") {
            updated.avatarURL = avatar.trString("medium") ?? avatar.trString("large") ?? avatar.trString("original")
        }
        return updated
    }

    // MARK: Search

    func search(query searchText: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult] {
        let object = try await jsonAPIRequest(
            "/anime",
            queryItems: [
                URLQueryItem(name: "filter[text]", value: searchText),
                URLQueryItem(name: "page[limit]", value: "10")
            ],
            token: account?.accessToken
        )
        let dataArray = object.trArray("data") ?? []
        return dataArray.compactMap { item -> RemoteTrackerResult? in
            guard let dict = item as? [String: Any] else { return nil }
            return Self.parseAnime(dict)
        }
    }

    // MARK: Push / pull

    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let resolved = try await resolvedAccount(account, credentials: credentials)
        guard let userId = TrackerAuthSupport.nonEmpty(resolved.remoteUserId) else {
            throw TrackerError.api("Identifiant utilisateur Kitsu introuvable.")
        }
        let listObject = try await jsonAPIRequest(
            "/library-entries",
            queryItems: [
                URLQueryItem(name: "filter[userId]", value: userId),
                URLQueryItem(name: "filter[animeId]", value: link.remoteId),
                URLQueryItem(name: "include", value: "anime")
            ],
            token: resolved.accessToken
        )
        let entries = (listObject.trArray("data") ?? []).compactMap { $0 as? [String: Any] }
        let existingId = entries.first?.trString("id")

        var progress = max(0, link.progress)
        if let total = link.totalEpisodes, total > 0, link.status != .repeating {
            progress = min(progress, total)
        }
        var attributes: [String: Any] = [
            "status": Self.kitsuStatus(link.status),
            "progress": progress,
            "reconsuming": link.status == .repeating
        ]
        if link.score > 0 {
            attributes["ratingTwenty"] = Self.ratingTwenty(from: link.score)
        } else if existingId != nil {
            attributes["ratingTwenty"] = NSNull()
        }
        if let start = link.startDate {
            attributes["startedAt"] = Self.kitsuDate(start)
        }
        if let finish = link.finishDate {
            attributes["finishedAt"] = Self.kitsuDate(finish)
        }

        let response: [String: Any]
        if let existingId {
            let body: [String: Any] = [
                "data": [
                    "id": existingId,
                    "type": "libraryEntries",
                    "attributes": attributes
                ]
            ]
            response = try await jsonAPIRequest("/library-entries/\(existingId)", method: "PATCH", token: resolved.accessToken, body: body)
        } else {
            let body: [String: Any] = [
                "data": [
                    "type": "libraryEntries",
                    "attributes": attributes,
                    "relationships": [
                        "user": ["data": ["type": "users", "id": userId]],
                        "anime": ["data": ["type": "anime", "id": link.remoteId]]
                    ]
                ]
            ]
            response = try await jsonAPIRequest("/library-entries", method: "POST", token: resolved.accessToken, body: body)
        }
        return Self.parseLibraryEntry(response, link: link, includedEpisodes: nil)
    }

    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let resolved = try await resolvedAccount(account, credentials: credentials)
        guard let userId = TrackerAuthSupport.nonEmpty(resolved.remoteUserId) else {
            throw TrackerError.api("Identifiant utilisateur Kitsu introuvable.")
        }
        let object = try await jsonAPIRequest(
            "/library-entries",
            queryItems: [
                URLQueryItem(name: "filter[userId]", value: userId),
                URLQueryItem(name: "filter[animeId]", value: remoteId),
                URLQueryItem(name: "include", value: "anime")
            ],
            token: resolved.accessToken
        )
        let entries = (object.trArray("data") ?? []).compactMap { $0 as? [String: Any] }
        guard let entry = entries.first else { return nil }
        var episodes: Int?
        if let included = object.trArray("included") {
            for item in included {
                guard let dict = item as? [String: Any] else { continue }
                if dict.trString("type") == "anime" {
                    episodes = (dict.trDict("attributes") ?? [:]).trInt("episodeCount")
                    break
                }
            }
        }
        var wrapped: [String: Any] = ["data": entry]
        if let included = object.trArray("included") { wrapped["included"] = included }
        let fallback = TrackerLink(animeId: "", tracker: .kitsu, remoteId: remoteId)
        return Self.parseLibraryEntry(wrapped, link: fallback, includedEpisodes: episodes)
    }

    // MARK: Mapping

    private func resolvedAccount(_ account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        if let id = TrackerAuthSupport.nonEmpty(account.remoteUserId), !id.isEmpty {
            return account
        }
        return try await fetchProfile(account: account, credentials: credentials)
    }

    private static func parseAnime(_ dict: [String: Any]) -> RemoteTrackerResult? {
        guard let id = dict.trString("id") ?? dict.trInt("id").map({ String($0) }) else { return nil }
        let attributes = dict.trDict("attributes") ?? [:]
        let titles = attributes.trDict("titles") ?? [:]
        let title = attributes.trString("canonicalTitle")
            ?? titles.trString("en")
            ?? titles.trString("en_jp")
            ?? titles.trString("ja_jp")
            ?? "Sans titre"
        let poster = attributes.trDict("posterImage") ?? [:]
        let cover = poster.trString("large") ?? poster.trString("medium") ?? poster.trString("original")
        let year = TrackerDate.parseDay(attributes.trString("startDate")).flatMap {
            Calendar(identifier: .gregorian).dateComponents([.year], from: $0).year
        } ?? TrackerDate.year(from: attributes.trString("startDate"))
        return RemoteTrackerResult(
            remoteId: id,
            title: title,
            coverURL: cover,
            episodes: attributes.trInt("episodeCount"),
            format: attributes.trString("subtype"),
            year: year,
            synopsis: TrackerAuthSupport.nonEmpty(attributes.trString("synopsis") ?? attributes.trString("description"))
        )
    }

    private static func parseLibraryEntry(_ object: [String: Any], link: TrackerLink, includedEpisodes: Int?) -> TrackerRemoteEntry? {
        guard let data = object.trDict("data"), let attributes = data.trDict("attributes") else {
            return nil
        }
        let baseStatus = localStatus(attributes.trString("status"))
        let status: TrackerStatus = attributes.trBool("reconsuming") == true ? .repeating : baseStatus
        let progress = attributes.trInt("progress") ?? link.progress
        let score = (attributes.trDouble("ratingTwenty") ?? 0) * 5
        var total = includedEpisodes
        if total == nil, let included = object.trArray("included") {
            for item in included {
                guard let dict = item as? [String: Any], dict.trString("type") == "anime" else { continue }
                total = (dict.trDict("attributes") ?? [:]).trInt("episodeCount")
                break
            }
        }
        return TrackerRemoteEntry(
            remoteId: link.remoteId,
            status: status,
            score: min(max(score, 0), 100),
            progress: max(0, progress),
            totalEpisodes: total ?? link.totalEpisodes,
            startDate: TrackerDate.parseDay(attributes.trString("startedAt")) ?? link.startDate,
            finishDate: TrackerDate.parseDay(attributes.trString("finishedAt")) ?? link.finishDate
        )
    }

    private static func kitsuStatus(_ status: TrackerStatus) -> String {
        switch status {
        case .current, .repeating: return "current"
        case .planning: return "planned"
        case .completed: return "completed"
        case .dropped: return "dropped"
        case .paused: return "on_hold"
        }
    }

    private static func localStatus(_ raw: String?) -> TrackerStatus {
        switch (raw ?? "").lowercased() {
        case "current": return .current
        case "planned": return .planning
        case "completed": return .completed
        case "dropped": return .dropped
        case "on_hold": return .paused
        default: return .current
        }
    }

    /// Link scores use a 0...100 scale for Kitsu; Kitsu stores 0...20 in `ratingTwenty`.
    private static func ratingTwenty(from score: Double) -> Int {
        let clamped = min(max(score, 0), 100)
        return min(max(Int((clamped / 5.0).rounded()), 1), 20)
    }

    /// Kitsu expects `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'` timestamps in UTC.
    private static func kitsuDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: date)
    }
}
