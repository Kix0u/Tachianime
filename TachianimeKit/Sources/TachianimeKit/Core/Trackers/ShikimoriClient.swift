import Foundation

struct ShikimoriClient: TrackerClient {
    let service: TrackerService = .shikimori

    private static let apiBase = "https://shikimori.io/api"
    private static let authorizeURL = "https://shikimori.io/oauth/authorize"
    private static let tokenURL = "https://shikimori.io/oauth/token"

    // MARK: OAuth (authorization code + PKCE S256, optional client secret)

    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest {
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.shikimori)
        }
        let verifier = TrackerPKCE.randomString(length: 64)
        let challenge = TrackerPKCE.challengeS256(for: verifier)
        let state = TrackerPKCE.randomString(length: 24)
        let url = URL(string: Self.authorizeURL)!.appendingTrackerQuery([
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: service.redirectURI),
            URLQueryItem(name: "scope", value: "user_rates"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
        return TrackerOAuthRequest(url: url, codeVerifier: verifier, state: state)
    }

    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount {
        let callback = TrackerCallback.parameters(from: callbackURL)
        try TrackerAuthSupport.oauthError(from: callback, tracker: .shikimori)
        try TrackerAuthSupport.validateState(request: request, callback: callback, tracker: .shikimori)
        guard let code = callback["code"], !code.isEmpty else {
            throw TrackerError.invalidResponse
        }
        guard let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.missingClientID(.shikimori)
        }
        var form: [String: String] = [
            "grant_type": "authorization_code",
            "client_id": clientId,
            "redirect_uri": service.redirectURI,
            "code": code,
            "code_verifier": request.codeVerifier ?? ""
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
        return try TrackerAuthSupport.tokenAccount(from: data, tracker: .shikimori)
    }

    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let refreshToken = TrackerAuthSupport.nonEmpty(account.refreshToken),
              let clientId = TrackerAuthSupport.nonEmpty(credentials.clientId) else {
            throw TrackerError.notAuthenticated(.shikimori)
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
        var refreshed = try TrackerAuthSupport.tokenAccount(from: data, tracker: .shikimori, previous: account)
        if refreshed.refreshToken == nil { refreshed.refreshToken = account.refreshToken }
        return refreshed
    }

    // MARK: Transport

    private func apiRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        account: TrackerAccount?,
        body: [String: Any]? = nil
    ) async throws -> Any {
        let base = URL(string: Self.apiBase + path)!
        let url = queryItems.isEmpty ? base : base.appendingTrackerQuery(queryItems)
        var headers: [String: String] = [
            "User-Agent": TrackerHTTP.userAgent,
            "Accept": "application/json"
        ]
        if let token = account?.accessToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        var bodyData: Data?
        if let body {
            headers["Content-Type"] = "application/json"
            bodyData = try TrackerHTTP.jsonData(body)
        }
        let request = TrackerHTTP.request(url: url, method: method, headers: headers, body: bodyData)
        let (data, _) = try await TrackerHTTP.send(request)
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) ?? [:]
    }

    // MARK: Profile

    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount {
        guard let object = try await apiRequest(path: "/users/whoami", account: account) as? [String: Any] else {
            throw TrackerError.invalidResponse
        }
        guard let id = object.trInt("id") ?? Int(object.trString("id") ?? "") else {
            throw TrackerError.invalidResponse
        }
        var updated = account
        updated.remoteUserId = String(id)
        updated.username = object.trString("nickname") ?? object.trString("name")
        if let avatar = TrackerAuthSupport.nonEmpty(object.trString("avatar")) {
            updated.avatarURL = Self.absoluteURL(avatar)
        }
        return updated
    }

    // MARK: Search

    func search(query searchText: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult] {
        let result = try await apiRequest(
            path: "/animes",
            queryItems: [
                URLQueryItem(name: "order", value: "popularity"),
                URLQueryItem(name: "search", value: searchText),
                URLQueryItem(name: "limit", value: "20")
            ],
            account: account
        )
        let items: [Any]
        if let array = result as? [Any] {
            items = array
        } else if let object = result as? [String: Any], let array = object.trArray("animes") {
            items = array
        } else {
            items = []
        }
        return items.compactMap { item -> RemoteTrackerResult? in
            guard let dict = item as? [String: Any],
                  let id = dict.trInt("id") ?? Int(dict.trString("id") ?? "") else { return nil }
            let title = dict.trString("russian") ?? dict.trString("name") ?? "Sans titre"
            let image = dict.trDict("image") ?? [:]
            let rawCover = image.trString("original") ?? image.trString("preview") ?? image.trString("x96")
            let format = dict.trString("kind")?.uppercased()
            let synopsis = Self.plainText(dict.trString("description"))
            return RemoteTrackerResult(
                remoteId: String(id),
                title: title,
                coverURL: rawCover.map { Self.absoluteURL($0) },
                episodes: dict.trInt("episodes"),
                format: format,
                year: TrackerDate.year(from: dict.trString("aired_on")),
                synopsis: synopsis
            )
        }
    }

    // MARK: Push / pull

    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let resolved = try await resolvedAccount(account)
        guard let userId = TrackerAuthSupport.nonEmpty(resolved.remoteUserId) else {
            throw TrackerError.api("Identifiant utilisateur Shikimori introuvable.")
        }
        let existing = try await apiRequest(
            path: "/v2/user_rates",
            queryItems: [
                URLQueryItem(name: "user_id", value: userId),
                URLQueryItem(name: "target_type", value: "Anime"),
                URLQueryItem(name: "target_id", value: link.remoteId)
            ],
            account: resolved
        )
        let rateId = Self.firstRateId(in: existing)
        let score = Int(min(max(link.score, 0), 10).rounded())
        var rate: [String: Any] = [
            "status": Self.shikimoriStatus(link.status),
            "score": score,
            "episodes": max(0, link.progress)
        ]
        if let rateId {
            _ = try await apiRequest(
                path: "/v2/user_rates/\(rateId)",
                method: "PATCH",
                account: resolved,
                body: ["user_rate": rate]
            )
        } else {
            rate["user_id"] = Int(userId) ?? userId
            rate["target_id"] = Int(link.remoteId) ?? link.remoteId
            rate["target_type"] = "Anime"
            _ = try await apiRequest(
                path: "/v2/user_rates",
                method: "POST",
                account: resolved,
                body: ["user_rate": rate]
            )
        }
        return TrackerRemoteEntry(
            remoteId: link.remoteId,
            status: link.status,
            score: link.score,
            progress: link.progress,
            totalEpisodes: link.totalEpisodes,
            startDate: link.startDate,
            finishDate: link.finishDate
        )
    }

    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry? {
        let resolved = try await resolvedAccount(account)
        guard let userId = TrackerAuthSupport.nonEmpty(resolved.remoteUserId) else {
            throw TrackerError.api("Identifiant utilisateur Shikimori introuvable.")
        }
        let result = try await apiRequest(
            path: "/v2/user_rates",
            queryItems: [
                URLQueryItem(name: "user_id", value: userId),
                URLQueryItem(name: "target_type", value: "Anime"),
                URLQueryItem(name: "target_id", value: remoteId)
            ],
            account: resolved
        )
        let rates: [[String: Any]]
        if let array = result as? [Any] {
            rates = array.compactMap { $0 as? [String: Any] }
        } else if let object = result as? [String: Any] {
            if let array = object.trArray("user_rates") {
                rates = array.compactMap { $0 as? [String: Any] }
            } else if object["id"] != nil {
                rates = [object]
            } else {
                rates = []
            }
        } else {
            rates = []
        }
        guard let rate = rates.first(where: { ($0.trInt("target_id").map { String($0) } ?? $0.trString("target_id")) == remoteId }) ?? rates.first else {
            return nil
        }
        // The rate payload does not carry the total episode count: read it from the anime record.
        var totalEpisodes: Int?
        if let rawAnime = try? await apiRequest(path: "/animes/\(remoteId)", account: resolved) {
            totalEpisodes = (rawAnime as? [String: Any])?.trInt("episodes")
        }
        return TrackerRemoteEntry(
            remoteId: remoteId,
            status: Self.localStatus(rate.trString("status")),
            score: min(max(rate.trDouble("score") ?? 0, 0), 10),
            progress: max(0, rate.trInt("episodes") ?? 0),
            totalEpisodes: totalEpisodes,
            startDate: TrackerDate.parseDay(rate.trString("created_at")),
            finishDate: TrackerDate.parseDay(rate.trString("updated_at"))
        )
    }

    // MARK: Mapping

    private func resolvedAccount(_ account: TrackerAccount) async throws -> TrackerAccount {
        if let id = TrackerAuthSupport.nonEmpty(account.remoteUserId), !id.isEmpty {
            return account
        }
        return try await fetchProfile(account: account, credentials: TrackerCredentials())
    }

    private static func firstRateId(in result: Any) -> String? {
        if let array = result as? [Any] {
            return (array.first as? [String: Any]).flatMap { $0.trInt("id").map { String($0) } ?? $0.trString("id") }
        }
        if let object = result as? [String: Any] {
            if let id = object.trInt("id").map({ String($0) }) ?? object.trString("id") {
                return id
            }
            if let array = object.trArray("user_rates") {
                return (array.first as? [String: Any]).flatMap { $0.trInt("id").map { String($0) } ?? $0.trString("id") }
            }
        }
        return nil
    }

    private static func absoluteURL(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("http") { return raw }
        if raw.hasPrefix("/") { return "https://shikimori.io" + raw }
        return "https://shikimori.io/" + raw
    }

    /// Converts Shikimori's BB-code/HTML description into readable plain text.
    private static func plainText(_ raw: String?) -> String? {
        guard let raw = TrackerAuthSupport.nonEmpty(raw) else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: "[br]", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "\\[[^\\]]+\\]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return TrackerAuthSupport.nonEmpty(cleaned)
    }

    private static func shikimoriStatus(_ status: TrackerStatus) -> String {
        switch status {
        case .current: return "watching"
        case .planning: return "planned"
        case .completed: return "completed"
        case .dropped: return "dropped"
        case .paused: return "on_hold"
        case .repeating: return "rewatching"
        }
    }

    private static func localStatus(_ raw: String?) -> TrackerStatus {
        switch (raw ?? "").lowercased() {
        case "watching": return .current
        case "planned": return .planning
        case "completed": return .completed
        case "dropped": return .dropped
        case "on_hold": return .paused
        case "rewatching": return .repeating
        default: return .current
        }
    }
}
