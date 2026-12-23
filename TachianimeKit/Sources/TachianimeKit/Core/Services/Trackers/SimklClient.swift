import Foundation

struct SimklClient: TrackerClient {
    let service: TrackerService = .simkl

    private static let apiBase = "https://api.simkl.com"
    private static let authorizeURL = "https://simkl.com/oauth2/authorize"
    private static let tokenURL = "https://api.simkl.com/oauth2/token"
    private static let appName = "tachianime"
    private static let appVersion = "1.0"

    // MARK: OAuth (authorization code + PKCE S256, public client)

    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest {
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.simkl)
        }
        let verifier = TrackerPKCE.randomString(length: 64)
        let challenge = TrackerPKCE.challengeS256(for: verifier)
        let state = TrackerPKCE.randomString(length: 24)
        let url = URL(string: Self.authorizeURL)!.appendingTrackerQuery([
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: service.redirectURI),
            URLQueryItem(name: "scope", value: "media:read media:write"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
        return TrackerOAuthRequest(url: url, codeVerifier: verifier, state: state)
    }

    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let callback = TrackerCallback.parameters(from: callbackURL)
        try TrackerAuthSupport.oauthError(from: callback, tracker: .simkl)
        try TrackerAuthSupport.validateState(request: request, callback: callback, tracker: .simkl)
        guard let code = callback["code"], !code.isEmpty else {
            throw TrackerError.invalidResponse
        }
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.simkl)
        }
        let form: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": service.redirectURI,
            "client_id": clientId,
            "code_verifier": request.codeVerifier ?? ""
        ]
        let httpRequest = TrackerHTTP.request(
            url: URL(string: Self.tokenURL)!,
            method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: TrackerHTTP.formEncoded(form)
        )
        let (data, _) = try await TrackerHTTP.send(httpRequest)
        var account = try TrackerAuthSupport.tokenAccount(from: data, tracker: .simkl)
        let object = try TrackerHTTP.jsonObject(from: data)
        if let userId = object.trInt("user_id") ?? object.trInt("id") {
            account.remoteUserId = String(userId)
        }
        if let name = object.trString("user_name") ?? object.trString("username") ?? object.trString("name") {
            account.username = name
        }
        if let avatar = object.trString("avatar") {
            account.avatarURL = avatar
        }
        return account
    }

    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let refreshToken = TrackerAuthSupport.nonEmpty(account.refreshToken),
              let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.notAuthenticated(.simkl)
        }
        let form: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientId
        ]
        let httpRequest = TrackerHTTP.request(
            url: URL(string: Self.tokenURL)!,
            method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: TrackerHTTP.formEncoded(form)
        )
        let (data, _) = try await TrackerHTTP.send(httpRequest)
        var refreshed = try TrackerAuthSupport.tokenAccount(from: data, tracker: .simkl, previous: account)
        if refreshed.refreshToken == nil { refreshed.refreshToken = account.refreshToken }
        return refreshed
    }

    // MARK: Transport

    private func apiURL(_ path: String, queryItems: [URLQueryItem] = [], clientId: String) throws -> URL {
        guard let clientId = TrackerAuthSupport.nonEmpty(clientId) else {
            throw TrackerError.missingClientID(.simkl)
        }
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "app-name", value: Self.appName),
            URLQueryItem(name: "app-version", value: Self.appVersion)
        ]
        items.append(contentsOf: queryItems)
        guard let base = URL(string: Self.apiBase + path) else { throw TrackerError.invalidResponse }
        return base.appendingTrackerQuery(items)
    }

    private func get(_ path: String, queryItems: [URLQueryItem] = [], account: TrackerAccount?, credentials: TrackerCredentials) async throws -> Any {
        let url = try apiURL(path, queryItems: queryItems, clientId: credentials.clientId)
        var headers: [String: String] = ["Accept": "application/json"]
        if let token = account?.accessToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        let request = TrackerHTTP.request(url: url, method: "GET", headers: headers)
        let (data, _) = try await TrackerHTTP.send(request)
        if data.isEmpty { return [:] }
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TrackerError.invalidResponse
        }
    }

    private func post(_ path: String, body: [String: Any], account: TrackerAccount, credentials: TrackerCredentials) async throws -> [String: Any] {
        let url = try apiURL(path, clientId: credentials.clientId)
        let headers = [
            "Authorization": "Bearer \(account.accessToken)",
            "Content-Type": "application/json",
            "Accept": "application/json"
        ]
        let request = TrackerHTTP.request(url: url, method: "POST", headers: headers, body: try TrackerHTTP.jsonData(body))
        let (data, _) = try await TrackerHTTP.send(request)
        if data.isEmpty { return [:] }
        return (try? TrackerHTTP.jsonObject(from: data)) ?? [:]
    }

    // MARK: Profile

    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let response = try await get("/users/settings", account: account, credentials: credentials) as? [String: Any] else {
            throw TrackerError.invalidResponse
        }
        let user = response.trDict("user") ?? [:]
        let accountInfo = response.trDict("account") ?? [:]
        var updated = account
        if let id = TrackerJSON.numericId(accountInfo["id"]) {
            updated.remoteUserId = id
        }
        updated.username = user.trString("name")
        updated.avatarURL = user.trString("avatar")
        return updated
    }

    // MARK: Search

    func search(query searchText: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult] {
        let result = try await get(
            "/search/anime",
            queryItems: [
                URLQueryItem(name: "q", value: searchText),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "extended", value: "full")
            ],
            account: account,
            credentials: credentials
        )
        let items = (result as? [Any]) ?? []
        return items.compactMap { item -> RemoteTrackerResult? in
            guard let dict = item as? [String: Any] else { return nil }
            let ids = dict.trDict("ids") ?? [:]
            let remoteId = TrackerJSON.numericId(ids["simkl_id"])
                ?? TrackerJSON.numericId(ids["simkl"])
                ?? TrackerJSON.numericId(dict["simkl_id"])
                ?? TrackerJSON.numericId(dict["simkl"])
            guard let remoteId else { return nil }
            let title = dict.trString("title") ?? dict.trString("title_en") ?? dict.trString("title_romaji") ?? "Sans titre"
            let episodes = dict.trInt("ep_count") ?? dict.trInt("total_episodes") ?? dict.trInt("episodes")
            return RemoteTrackerResult(
                remoteId: remoteId,
                title: title,
                coverURL: Self.posterURL(dict.trString("poster")),
                episodes: episodes,
                format: dict.trString("type"),
                year: dict.trInt("year")
            )
        }
    }

    // MARK: Push / pull

    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let ids: [String: Any] = Self.ids(for: link.remoteId)
        let targetStatus = Self.simklStatus(link.status)
        let listResponse = try await post(
            "/sync/add-to-list",
            body: ["anime": [["to": targetStatus, "ids": ids]]],
            account: account,
            credentials: credentials
        )
        try Self.ensureResolved(listResponse, action: "ajout à la liste")
        // Simkl may adjust the status (e.g. completed becomes watching for an airing show).
        var resolvedStatus = link.status
        if let added = listResponse.trDict("added"),
           let shows = added.trArray("shows"),
           let first = shows.first as? [String: Any],
           let rawStatus = first.trString("to") {
            resolvedStatus = Self.localStatus(rawStatus)
        }
        let progress = max(0, link.progress)
        if progress > 0 {
            let episodes = (1...min(progress, 2000)).map { ["number": $0] as [String: Any] }
            let historyBody: [String: Any] = [
                "shows": [[
                    "ids": ids,
                    "seasons": [[
                        "number": 1,
                        "episodes": episodes
                    ]]
                ]]
            ]
            let historyResponse = try await post("/sync/history", body: historyBody, account: account, credentials: credentials)
            try Self.ensureResolved(historyResponse, action: "historique")
        }
        let rating = Int(min(max(link.score, 0), 10).rounded())
        if rating >= 1 {
            let ratingResponse = try await post(
                "/sync/ratings",
                body: ["anime": [["rating": rating, "ids": ids]]],
                account: account,
                credentials: credentials
            )
            try Self.ensureResolved(ratingResponse, action: "note")
        } else {
            // Remove a previous rating. Ignore failures: clearing an absent rating is not an error for the user.
            if let removalResponse = try? await post(
                "/sync/ratings/remove",
                body: ["anime": [["ids": ids]]],
                account: account,
                credentials: credentials
            ) {
                _ = try? Self.ensureResolved(removalResponse, action: "note")
            }
        }
        return TrackerRemoteEntry(
            remoteId: link.remoteId,
            status: resolvedStatus,
            score: link.score,
            progress: progress,
            totalEpisodes: link.totalEpisodes,
            startDate: link.startDate,
            finishDate: link.finishDate
        )
    }

    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        // The default (no `extended`) response includes watch state counters and `show.ids`.
        let result = try await get(
            "/sync/all-items/anime",
            account: account,
            credentials: credentials
        )
        guard let object = result as? [String: Any] else { return nil }
        let animeItems = (object.trArray("anime") ?? []).compactMap { $0 as? [String: Any] }
        guard let entry = animeItems.first(where: { Self.matches(entry: $0, remoteId: remoteId) }) else {
            return nil
        }
        let show = entry.trDict("show") ?? entry.trDict("anime") ?? entry
        let ids = show.trDict("ids") ?? entry.trDict("ids") ?? [:]
        let resolvedId = TrackerJSON.numericId(ids["simkl"]) ?? remoteId
        let progress = entry.trInt("watched_episodes_count") ?? entry.trInt("watched_episodes") ?? 0
        let total = entry.trInt("total_episodes_count") ?? show.trInt("total_episodes")
        let rating = entry.trDouble("user_rating") ?? 0
        let status = Self.localStatus(entry.trString("status"))
        let start = TrackerJSON.parseDateValue(entry["added_to_watchlist_at"])
        let lastWatched = TrackerJSON.parseDateValue(entry["last_watched_at"])
        return TrackerRemoteEntry(
            remoteId: resolvedId,
            title: show.trString("title") ?? entry.trString("title"),
            status: status,
            score: min(max(rating, 0), 10),
            progress: progress,
            totalEpisodes: total,
            startDate: start,
            finishDate: status == .completed ? (lastWatched ?? start) : nil
        )
    }

    // MARK: Mapping

    /// Simkl answers 201 even when an item could not be matched; surface that instead of a silent no-op.
    private static func ensureResolved(_ response: [String: Any], action: String) throws {
        guard let notFound = response.trDict("not_found") else { return }
        for key in ["movies", "shows", "anime", "episodes"] {
            if let items = notFound.trArray(key), !items.isEmpty {
                throw TrackerError.api("Simkl n'a pas reconnu cet animé (\(action)).")
            }
        }
    }

    private static func ids(for remoteId: String) -> [String: Any] {
        if let numeric = Int(remoteId) {
            return ["simkl": numeric]
        }
        return ["simkl": remoteId]
    }

    private static func matches(entry: [String: Any], remoteId: String) -> Bool {
        let show = entry.trDict("show") ?? entry.trDict("anime") ?? entry
        let ids = show.trDict("ids") ?? entry.trDict("ids") ?? [:]
        let candidate = TrackerJSON.numericId(ids["simkl"]) ?? TrackerJSON.numericId(ids["simkl_id"]) ?? TrackerJSON.numericId(entry["simkl_id"])
        return candidate == remoteId
    }

    private static func posterURL(_ raw: String?) -> String? {
        guard let raw = TrackerAuthSupport.nonEmpty(raw) else { return nil }
        if raw.lowercased().hasPrefix("http") { return raw }
        let cleaned = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        return "https://simkl.in/posters/\(cleaned)_m.jpg"
    }

    private static func simklStatus(_ status: TrackerStatus) -> String {
        switch status {
        case .current, .repeating: return "watching"
        case .planning: return "plantowatch"
        case .completed: return "completed"
        case .dropped: return "dropped"
        case .paused: return "hold"
        }
    }

    private static func localStatus(_ raw: String?) -> TrackerStatus {
        switch (raw ?? "").lowercased() {
        case "watching": return .current
        case "plantowatch": return .planning
        case "completed": return .completed
        case "dropped": return .dropped
        case "hold": return .paused
        default: return .current
        }
    }
}
