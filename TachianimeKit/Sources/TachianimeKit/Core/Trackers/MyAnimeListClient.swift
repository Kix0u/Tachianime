import Foundation

struct MyAnimeListClient: TrackerClient {
    let service: TrackerService = .myanimelist

    private static let apiBase = "https://api.myanimelist.net/v2"
    private static let authorizeURL = "https://myanimelist.net/v1/oauth2/authorize"
    private static let tokenURL = "https://myanimelist.net/v1/oauth2/token"

    // MARK: OAuth (authorization code + PKCE "plain")

    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest {
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.myanimelist)
        }
        let verifier = TrackerPKCE.randomString(length: 96)
        let state = TrackerPKCE.randomString(length: 24)
        let url = URL(string: Self.authorizeURL)!.appendingTrackerQuery([
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "redirect_uri", value: service.redirectURI),
            URLQueryItem(name: "code_challenge", value: verifier),
            URLQueryItem(name: "code_challenge_method", value: "plain")
        ])
        return TrackerOAuthRequest(url: url, codeVerifier: verifier, state: state)
    }

    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let callback = TrackerCallback.parameters(from: callbackURL)
        try TrackerAuthSupport.oauthError(from: callback, tracker: .myanimelist)
        try TrackerAuthSupport.validateState(request: request, callback: callback, tracker: .myanimelist)
        guard let code = callback["code"], !code.isEmpty else {
            throw TrackerError.invalidResponse
        }
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.myanimelist)
        }
        var form: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": service.redirectURI,
            "client_id": clientId,
            "code_verifier": request.codeVerifier ?? ""
        ]
        if let secret = TrackerAuthSupport.nonEmpty(credentials.clientSecret) {
            form["client_secret"] = secret
        }
        let body = TrackerHTTP.formEncoded(form)
        let httpRequest = TrackerHTTP.request(
            url: URL(string: Self.tokenURL)!,
            method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: body
        )
        let (data, _) = try await TrackerHTTP.send(httpRequest)
        return try TrackerAuthSupport.tokenAccount(from: data, tracker: .myanimelist)
    }

    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let refreshToken = TrackerAuthSupport.nonEmpty(account.refreshToken),
              let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.notAuthenticated(.myanimelist)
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
        var refreshed = try TrackerAuthSupport.tokenAccount(from: data, tracker: .myanimelist, previous: account)
        if refreshed.refreshToken == nil { refreshed.refreshToken = account.refreshToken }
        return refreshed
    }

    // MARK: Transport

    private func apiRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        account: TrackerAccount?,
        credentials: TrackerCredentials,
        form: [String: String]? = nil
    ) async throws -> Data {
        let base = URL(string: Self.apiBase + path)!
        let url = queryItems.isEmpty ? base : base.appendingTrackerQuery(queryItems)
        var headers: [String: String] = ["Accept": "application/json"]
        if let token = account?.accessToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        } else if let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) {
            headers["X-MAL-CLIENT-ID"] = clientId
        } else {
            throw TrackerError.missingClientID(.myanimelist)
        }
        var body: Data?
        if let form {
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = TrackerHTTP.formEncoded(form)
        }
        let request = TrackerHTTP.request(url: url, method: method, headers: headers, body: body)
        let (data, _) = try await TrackerHTTP.send(request)
        return data
    }

    // MARK: Profile

    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let data = try await apiRequest(
            path: "/users/@me",
            queryItems: [URLQueryItem(name: "fields", value: "id,name,picture")],
            account: account,
            credentials: credentials
        )
        let object = try TrackerHTTP.jsonObject(from: data)
        guard let id = object.trInt("id") ?? Int(object.trString("id") ?? "") else {
            throw TrackerError.invalidResponse
        }
        var updated = account
        updated.remoteUserId = String(id)
        updated.username = object.trString("name")
        updated.avatarURL = object.trString("picture")
        return updated
    }

    // MARK: Search

    func search(query searchText: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult] {
        let fields = "id,title,synopsis,main_picture,num_episodes,mean,status,start_season,media_type,start_date,alternative_titles"
        // MAL rejects queries longer than 64 characters with HTTP 400.
        let query = String(searchText.prefix(64))
        let data = try await apiRequest(
            path: "/anime",
            queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "nsfw", value: "true"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "fields", value: fields)
            ],
            account: account,
            credentials: credentials
        )
        let object = try TrackerHTTP.jsonObject(from: data)
        let entries = object.trArray("data") ?? []
        return entries.compactMap { item -> RemoteTrackerResult? in
            guard let wrapper = item as? [String: Any],
                  let node = wrapper.trDict("node"),
                  let id = node.trInt("id") else { return nil }
            let picture = node.trDict("main_picture") ?? [:]
            let coverURL = picture.trString("large") ?? picture.trString("medium")
            let year = (node.trDict("start_season") ?? [:]).trInt("year")
                ?? TrackerDate.year(from: node.trString("start_date"))
            return RemoteTrackerResult(
                remoteId: String(id),
                title: node.trString("title") ?? "Sans titre",
                coverURL: coverURL,
                episodes: node.trInt("num_episodes"),
                format: node.trString("media_type"),
                year: year,
                synopsis: TrackerAuthSupport.nonEmpty(node.trString("synopsis"))
            )
        }
    }

    // MARK: Push / pull

    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        var form: [String: String] = [
            "status": Self.malStatus(link.status),
            "num_watched_episodes": String(max(0, link.progress)),
            "score": String(Self.malScore(from: link.score))
        ]
        if link.status == .repeating {
            form["is_rewatching"] = "true"
        } else if link.status == .current {
            // Explicitly end a rewatch when the user switches back to a normal watch.
            form["is_rewatching"] = "false"
        }
        if let start = TrackerDate.dayString(link.startDate) {
            form["start_date"] = start
        }
        if let finish = TrackerDate.dayString(link.finishDate) {
            form["finish_date"] = finish
        }
        let data = try await apiRequest(
            path: "/anime/\(link.remoteId)/my_list_status",
            method: "PATCH",
            account: account,
            credentials: credentials,
            form: form
        )
        let object = try TrackerHTTP.jsonObject(from: data)
        let statusObject = object.trDict("my_list_status") ?? object
        guard !statusObject.isEmpty else { return nil }
        return Self.parseListStatus(statusObject, remoteId: link.remoteId)
    }

    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let data = try await apiRequest(
            path: "/anime/\(remoteId)",
            queryItems: [URLQueryItem(name: "fields", value: "my_list_status{start_date,finish_date},num_episodes")],
            account: account,
            credentials: credentials
        )
        let object = try TrackerHTTP.jsonObject(from: data)
        let total = object.trInt("num_episodes")
        guard let statusObject = object.trDict("my_list_status"), !statusObject.isEmpty else {
            return nil
        }
        return Self.parseListStatus(statusObject, remoteId: remoteId, totalEpisodes: total)
    }

    // MARK: Mapping

    private static func malStatus(_ status: TrackerStatus) -> String {
        switch status {
        case .current, .repeating: return "watching"
        case .planning: return "plan_to_watch"
        case .completed: return "completed"
        case .dropped: return "dropped"
        case .paused: return "on_hold"
        }
    }

    private static func localStatus(_ raw: String?) -> TrackerStatus {
        switch (raw ?? "").lowercased() {
        case "watching": return .current
        case "plan_to_watch", "plan_to_read": return .planning
        case "completed": return .completed
        case "dropped": return .dropped
        case "on_hold": return .paused
        default: return .current
        }
    }

    /// Converts a link score (0...100 scale for MAL in this app) to MAL's 0...10 integer score.
    private static func malScore(from score: Double) -> Int {
        let clamped = min(max(score, 0), 100)
        return min(max(Int((clamped / 10.0).rounded()), 0), 10)
    }

    private static func parseListStatus(_ object: [String: Any], remoteId: String, totalEpisodes: Int? = nil) -> TrackerRemoteEntry {
        let remoteScore = min(max(object.trDouble("score") ?? 0, 0), 10)
        let progress = object.trInt("num_episodes_watched") ?? object.trInt("num_watched_episodes") ?? 0
        let baseStatus = localStatus(object.trString("status"))
        let status: TrackerStatus = (baseStatus == .current && object.trBool("is_rewatching") == true) ? .repeating : baseStatus
        return TrackerRemoteEntry(
            remoteId: remoteId,
            status: status,
            score: remoteScore * 10,
            progress: max(0, progress),
            totalEpisodes: totalEpisodes,
            startDate: TrackerDate.parseDay(object.trString("start_date")),
            finishDate: TrackerDate.parseDay(object.trString("finish_date"))
        )
    }
}
