import Foundation

/// Normalized remote list entry returned by tracker clients.
struct TrackerRemoteEntry: Sendable {
    var remoteId: String?
    var title: String?
    var status: TrackerStatus
    var score: Double
    var progress: Int
    var totalEpisodes: Int?
    var startDate: Date?
    var finishDate: Date?

    init(
        remoteId: String? = nil,
        title: String? = nil,
        status: TrackerStatus,
        score: Double = 0,
        progress: Int = 0,
        totalEpisodes: Int? = nil,
        startDate: Date? = nil,
        finishDate: Date? = nil
    ) {
        self.remoteId = remoteId
        self.title = title
        self.status = status
        self.score = score
        self.progress = progress
        self.totalEpisodes = totalEpisodes
        self.startDate = startDate
        self.finishDate = finishDate
    }
}

/// One synchronized tracker provider.
/// Scores stored in `TrackerLink.score` use the scale `0...TrackerService.maximumScore`.
/// Clients convert to and from the provider scale.
protocol TrackerClient: Sendable {
    var service: TrackerService { get }
    func authorizationRequest(credentials: TrackerCredentials) throws -> TrackerOAuthRequest
    func exchangeAuthorization(callbackURL: URL, request: TrackerOAuthRequest, credentials: TrackerCredentials) async throws -> TrackerAccount
    func refreshToken(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount
    func fetchProfile(account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerAccount
    func search(query: String, account: TrackerAccount?, credentials: TrackerCredentials) async throws -> [RemoteTrackerResult]
    func push(link: TrackerLink, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry?
    func pull(remoteId: String, account: TrackerAccount, credentials: TrackerCredentials) async throws -> TrackerRemoteEntry?
}

enum TrackerAuthSupport {
    static func validateState(request: TrackerOAuthRequest, callback: [String: String], tracker: TrackerService) throws {
        if let expected = request.state, !expected.isEmpty {
            guard let received = callback["state"], received == expected else {
                throw TrackerError.invalidCredentials(tracker)
            }
        }
    }

    static func oauthError(from callback: [String: String], tracker: TrackerService) throws {
        guard let error = callback["error"], !error.isEmpty else { return }
        if error == "access_denied" {
            throw TrackerError.cancelled
        }
        if error == "invalid_client" || error == "invalid_grant" || error == "unauthorized_client" {
            throw TrackerError.invalidCredentials(tracker)
        }
        let description = callback["error_description"] ?? error
        throw TrackerError.api(description)
    }

    static func tokenAccount(
        from data: Data,
        tracker: TrackerService,
        previous: TrackerAccount? = nil
    ) throws -> TrackerAccount {
        let object = try TrackerHTTP.jsonObject(from: data)
        guard let token = object.trString("access_token"), !token.isEmpty else {
            throw TrackerError.invalidResponse
        }
        var account = previous ?? TrackerAccount(tracker: tracker, accessToken: token)
        account.accessToken = token
        if let refresh = object.trString("refresh_token"), !refresh.isEmpty {
            account.refreshToken = refresh
        }
        let expiresIn = object.trDouble("expires_in") ?? 86_400
        let createdAt = object.trDouble("created_at")
        let base = createdAt.map { Date(timeIntervalSince1970: $0) } ?? Date()
        account.expiresAt = base.addingTimeInterval(expiresIn)
        return account
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
