import Foundation
import SwiftUI

/// Coordinates tracker accounts (OAuth2), remote searches and synchronization of library progress.
@MainActor
final class TrackerManager: ObservableObject {
    @Published private(set) var accounts: [TrackerService: TrackerAccount] = [:]
    @Published private(set) var links: [TrackerLink] = []
    @Published private(set) var syncingTrackers: Set<TrackerService> = []
    @Published var lastError: String?

    let database: AppDatabase
    let settings: AppSettings

    private let oauthSession = TrackerOAuthSession()
    private let clients: [TrackerService: any TrackerClient]
    private let clientIdDefaultsPrefix = "tachianime.tracker.clientId."
    /// Coalesces concurrent token refreshes per tracker (refresh tokens rotate or invalidate previous access tokens).
    private var refreshTasks: [TrackerService: Task<TrackerAccount, Error>] = [:]

    init(database: AppDatabase, settings: AppSettings) {
        self.database = database
        self.settings = settings
        self.clients = [
            .anilist: AniListClient(),
            .myanimelist: MyAnimeListClient(),
            .kitsu: KitsuClient(),
            .simkl: SimklClient(),
            .shikimori: ShikimoriClient()
        ]
        load()
    }

    // MARK: - Loading and accounts

    func load() {
        var loaded: [TrackerService: TrackerAccount] = [:]
        for tracker in TrackerService.allCases {
            if let data = KeychainStore.load(account: Self.accountKey(tracker)),
               let account = try? JSONDecoder().decode(TrackerAccount.self, from: data) {
                loaded[tracker] = account
            }
        }
        accounts = loaded
        refreshLinks()
    }

    func refreshLinks() {
        links = (try? database.fetchTrackerLinks()) ?? []
    }

    func isAuthenticated(_ tracker: TrackerService) -> Bool {
        accounts[tracker] != nil
    }

    func account(for tracker: TrackerService) -> TrackerAccount? {
        accounts[tracker]
    }

    func links(for animeId: String) -> [TrackerLink] {
        links.filter { $0.animeId == animeId }
    }

    func isTracked(animeId: String) -> Bool {
        links.contains { $0.animeId == animeId }
    }

    // MARK: - Credentials

    func credentials(for tracker: TrackerService) -> TrackerCredentials {
        let clientId = UserDefaults.standard.string(forKey: clientIdDefaultsPrefix + tracker.rawValue) ?? ""
        let secret = KeychainStore.loadString(account: Self.secretKey(tracker))
        return TrackerCredentials(clientId: clientId, clientSecret: secret)
    }

    func setCredentials(_ credentials: TrackerCredentials, for tracker: TrackerService) {
        let clientId = credentials.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        if clientId.isEmpty {
            UserDefaults.standard.removeObject(forKey: clientIdDefaultsPrefix + tracker.rawValue)
        } else {
            UserDefaults.standard.set(clientId, forKey: clientIdDefaultsPrefix + tracker.rawValue)
        }
        let secretKey = Self.secretKey(tracker)
        if let secret = credentials.clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            KeychainStore.saveString(secret, account: secretKey)
        } else {
            KeychainStore.delete(account: secretKey)
        }
    }

    // MARK: - OAuth login

    func login(tracker: TrackerService) async throws -> TrackerAccount {
        let credentials = credentials(for: tracker)
        guard TrackerAuthSupport.nonEmpty(credentials.clientId) != nil else {
            throw TrackerError.missingClientID(tracker)
        }
        if tracker.needsClientSecret, TrackerAuthSupport.nonEmpty(credentials.clientSecret) == nil {
            throw TrackerError.missingClientSecret(tracker)
        }
        guard let client = clients[tracker] else {
            throw TrackerError.invalidResponse
        }
        let request: TrackerOAuthRequest
        do {
            request = try client.authorizationRequest(credentials: credentials)
        } catch let error as TrackerError {
            throw error
        } catch {
            throw TrackerError.network(error.localizedDescription)
        }
        let callbackURL = try await oauthSession.authenticate(url: request.url, callbackScheme: "tachianime")
        do {
            var account = try await client.exchangeAuthorization(
                callbackURL: callbackURL,
                request: request,
                credentials: credentials
            )
            // The token is valid even if the profile endpoint is temporarily unavailable.
            if let profile = try? await client.fetchProfile(account: account, credentials: credentials) {
                account = profile
            }
            storeAccount(account, for: tracker)
            lastError = nil
            NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
            return account
        } catch let failure as TrackerAPIFailure {
            if failure.statusCode == 400 || failure.statusCode == 401 || failure.statusCode == 422 {
                throw TrackerError.invalidCredentials(tracker)
            }
            throw mapFailure(failure, tracker: tracker)
        } catch let error as TrackerError {
            throw error
        } catch {
            let mapped = TrackerError.network(error.localizedDescription)
            throw mapped
        }
    }

    func logout(tracker: TrackerService) {
        KeychainStore.delete(account: Self.accountKey(tracker))
        accounts[tracker] = nil
        lastError = nil
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
    }

    private func storeAccount(_ account: TrackerAccount, for tracker: TrackerService) {
        accounts[tracker] = account
        if let data = try? JSONEncoder().encode(account) {
            KeychainStore.save(data, account: Self.accountKey(tracker))
        }
    }

    // MARK: - Remote search and links

    func searchRemote(tracker: TrackerService, query: String) async throws -> [RemoteTrackerResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let client = clients[tracker] else { throw TrackerError.invalidResponse }
        let credentials = credentials(for: tracker)
        let account = try? await validAccount(for: tracker)
        do {
            return try await client.search(query: trimmed, account: account, credentials: credentials)
        } catch let failure as TrackerAPIFailure {
            if failure.statusCode == 401, account != nil {
                let refreshed = try await refreshAccount(tracker)
                do {
                    return try await client.search(query: trimmed, account: refreshed, credentials: credentials)
                } catch let retryFailure as TrackerAPIFailure {
                    throw mapFailure(retryFailure, tracker: tracker)
                } catch let error as TrackerError {
                    throw error
                } catch {
                    throw TrackerError.network(error.localizedDescription)
                }
            }
            throw mapFailure(failure, tracker: tracker)
        } catch let error as TrackerError {
            throw error
        } catch {
            throw TrackerError.network(error.localizedDescription)
        }
    }

    func link(anime: Anime, tracker: TrackerService, remote: RemoteTrackerResult) async throws -> TrackerLink {
        let seenEpisodes = (try? database.fetchEpisodes(animeId: anime.id))?.filter(\.seen).count ?? 0
        let localProgress = max(seenEpisodes, 0)
        var link = TrackerLink(
            animeId: anime.id,
            tracker: tracker,
            remoteId: remote.remoteId,
            remoteTitle: remote.title,
            status: .current,
            score: 0,
            progress: localProgress,
            totalEpisodes: remote.episodes,
            startDate: localProgress > 0 ? Date() : nil,
            finishDate: nil,
            lastSyncedAt: nil,
            enabled: true
        )
        var hasRemoteEntry = false
        var pullFailed = false
        if isAuthenticated(tracker), let client = clients[tracker] {
            do {
                let existing = try await withAuthorized(tracker) { account, credentials in
                    try await client.pull(remoteId: remote.remoteId, account: account, credentials: credentials)
                }
                if let existing {
                    // The entry already exists remotely: keep its status, score and dates, and never lower progress.
                    hasRemoteEntry = true
                    link.status = existing.status
                    link.score = min(max(existing.score, 0), tracker.maximumScore)
                    link.progress = max(existing.progress, localProgress)
                    link.totalEpisodes = existing.totalEpisodes ?? remote.episodes ?? link.totalEpisodes
                    link.startDate = existing.startDate ?? link.startDate
                    link.finishDate = existing.finishDate
                    link.lastSyncedAt = Date()
                }
            } catch {
                // Without a successful pull we must not push defaults over an existing remote entry.
                pullFailed = true
                lastError = error.localizedDescription
            }
        }
        try database.saveTrackerLink(link)
        refreshLinks()
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
        if isAuthenticated(tracker), !pullFailed, (!hasRemoteEntry || link.progress > 0) {
            do {
                try await sync(link: link)
            } catch {
                lastError = error.localizedDescription
            }
        }
        return links.first(where: { $0.id == link.id }) ?? link
    }

    func unlink(animeId: String, tracker: TrackerService) throws {
        try database.deleteTrackerLink(id: TrackerLink.makeID(animeId: animeId, tracker: tracker))
        refreshLinks()
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
    }

    func updateLink(_ link: TrackerLink, push: Bool = true) async throws {
        var sanitized = link
        sanitized.score = min(max(link.score, 0), link.tracker.maximumScore)
        sanitized.progress = max(0, link.progress)
        sanitized.id = TrackerLink.makeID(animeId: link.animeId, tracker: link.tracker)
        try database.saveTrackerLink(sanitized)
        refreshLinks()
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
        guard push, isAuthenticated(sanitized.tracker) else { return }
        do {
            try await sync(link: sanitized)
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    // MARK: - Synchronization

    func sync(link: TrackerLink) async throws {
        guard let client = clients[link.tracker] else { throw TrackerError.invalidResponse }
        do {
            let remote = try await withAuthorized(link.tracker) { account, credentials in
                try await client.push(link: link, account: account, credentials: credentials)
            }
            var updated = link
            if let remote {
                updated.status = remote.status
                if remote.progress > 0 || link.progress <= 0 {
                    updated.progress = max(0, remote.progress)
                }
                if remote.score > 0 || link.score <= 0 {
                    updated.score = min(max(remote.score, 0), link.tracker.maximumScore)
                }
                if let total = remote.totalEpisodes, total > 0 {
                    updated.totalEpisodes = total
                }
                if let start = remote.startDate { updated.startDate = start }
                if let finish = remote.finishDate { updated.finishDate = finish }
            }
            updated.lastSyncedAt = Date()
            try database.saveTrackerLink(updated)
            refreshLinks()
            lastError = nil
            NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
        } catch let failure as TrackerAPIFailure {
            let mapped = mapFailure(failure, tracker: link.tracker)
            lastError = mapped.localizedDescription
            throw mapped
        } catch let error as TrackerError {
            lastError = error.localizedDescription
            throw error
        } catch {
            let mapped = TrackerError.network(error.localizedDescription)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    func pull(link: TrackerLink) async throws -> TrackerLink {
        guard let client = clients[link.tracker] else { throw TrackerError.invalidResponse }
        do {
            let remote = try await withAuthorized(link.tracker) { account, credentials in
                try await client.pull(remoteId: link.remoteId, account: account, credentials: credentials)
            }
            var updated = link
            if let remote {
                updated.status = remote.status
                updated.score = min(max(remote.score, 0), link.tracker.maximumScore)
                updated.progress = max(0, remote.progress)
                if let total = remote.totalEpisodes, total > 0 { updated.totalEpisodes = total }
                if let start = remote.startDate { updated.startDate = start }
                if let finish = remote.finishDate { updated.finishDate = finish }
            }
            updated.lastSyncedAt = Date()
            try database.saveTrackerLink(updated)
            refreshLinks()
            lastError = nil
            NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
            return updated
        } catch let failure as TrackerAPIFailure {
            let mapped = mapFailure(failure, tracker: link.tracker)
            lastError = mapped.localizedDescription
            throw mapped
        } catch let error as TrackerError {
            lastError = error.localizedDescription
            throw error
        } catch {
            let mapped = TrackerError.network(error.localizedDescription)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    /// Updates local progress for every tracked entry linked to the anime (including merged sources) and pushes it.
    func syncEpisodeSeen(anime: Anime, episodeNumber: Double) async {
        guard episodeNumber > 0 else { return }
        let watched = max(1, Int(episodeNumber))
        var targetIds: Set<String> = [anime.id]
        if let primaryId = anime.mergedInto {
            targetIds.insert(primaryId)
        }
        if let all = try? database.fetchAllAnime() {
            for item in all where item.mergedInto == anime.id {
                targetIds.insert(item.id)
            }
        }
        let matching = links.filter { targetIds.contains($0.animeId) && $0.enabled }
        guard !matching.isEmpty else { return }

        var updatedLinks: [TrackerLink] = []
        for link in matching {
            var updated = link
            updated.progress = max(updated.progress, watched)
            if updated.status == .planning, updated.progress > 0 {
                updated.status = .current
            }
            if updated.startDate == nil {
                updated.startDate = Date()
            }
            if let total = updated.totalEpisodes, total > 0, updated.progress >= total, updated.status != .repeating {
                updated.status = .completed
                if updated.finishDate == nil { updated.finishDate = Date() }
            }
            if updated.status == .completed, updated.finishDate == nil {
                updated.finishDate = Date()
            }
            do {
                try database.saveTrackerLink(updated)
                updatedLinks.append(updated)
            } catch {
                lastError = error.localizedDescription
            }
        }
        refreshLinks()
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)

        var failures: [String] = []
        for link in updatedLinks where isAuthenticated(link.tracker) {
            do {
                try await sync(link: link)
            } catch {
                failures.append("\(link.tracker.displayName) : \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            lastError = failures.joined(separator: "\n")
        }
    }

    func syncAll() async {
        guard syncingTrackers.isEmpty else { return }
        let targets = links.filter { $0.enabled && isAuthenticated($0.tracker) }
        guard !targets.isEmpty else { return }
        syncingTrackers.formUnion(targets.map(\.tracker))
        defer { syncingTrackers.removeAll() }
        var failures: [String] = []
        for link in targets {
            do {
                try await sync(link: link)
            } catch {
                failures.append("\(link.tracker.displayName) : \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            lastError = failures.joined(separator: "\n")
        }
    }

    // MARK: - Account refresh helpers

    private func validAccount(for tracker: TrackerService) async throws -> TrackerAccount {
        guard let account = accounts[tracker] else {
            throw TrackerError.notAuthenticated(tracker)
        }
        if let expiresAt = account.expiresAt, expiresAt.timeIntervalSinceNow < 60, TrackerAuthSupport.nonEmpty(account.refreshToken) != nil {
            if let refreshed = try? await refreshAccount(tracker) {
                return refreshed
            }
        }
        return account
    }

    private func refreshAccount(_ tracker: TrackerService) async throws -> TrackerAccount {
        if let existing = refreshTasks[tracker] {
            return try await existing.value
        }
        guard let account = accounts[tracker],
              TrackerAuthSupport.nonEmpty(account.refreshToken) != nil,
              let client = clients[tracker] else {
            throw TrackerError.notAuthenticated(tracker)
        }
        let credentials = credentials(for: tracker)
        let task = Task { @MainActor in
            do {
                var refreshed = try await client.refreshToken(account: account, credentials: credentials)
                if TrackerAuthSupport.nonEmpty(refreshed.username) == nil {
                    if let profile = try? await client.fetchProfile(account: refreshed, credentials: credentials) {
                        refreshed = profile
                    }
                }
                self.storeAccount(refreshed, for: tracker)
                return refreshed
            } catch let failure as TrackerAPIFailure {
                throw self.mapFailure(failure, tracker: tracker)
            } catch let error as TrackerError {
                throw error
            } catch {
                throw TrackerError.network(error.localizedDescription)
            }
        }
        refreshTasks[tracker] = task
        defer { refreshTasks[tracker] = nil }
        return try await task.value
    }

    /// Runs an authenticated operation, refreshing the token once on a 401 response.
    private func withAuthorized<T>(
        _ tracker: TrackerService,
        _ operation: (TrackerAccount, TrackerCredentials) async throws -> T
    ) async throws -> T {
        let credentials = credentials(for: tracker)
        var account = try await validAccount(for: tracker)
        do {
            return try await operation(account, credentials)
        } catch let failure as TrackerAPIFailure where failure.statusCode == 401 {
            let refreshed = try await refreshAccount(tracker)
            account = refreshed
            do {
                return try await operation(account, credentials)
            } catch let retryFailure as TrackerAPIFailure {
                throw mapFailure(retryFailure, tracker: tracker)
            } catch let error as TrackerError {
                throw error
            } catch {
                throw TrackerError.network(error.localizedDescription)
            }
        } catch let failure as TrackerAPIFailure {
            throw mapFailure(failure, tracker: tracker)
        } catch let error as TrackerError {
            throw error
        } catch {
            throw TrackerError.network(error.localizedDescription)
        }
    }

    private func mapFailure(_ failure: TrackerAPIFailure, tracker: TrackerService) -> TrackerError {
        switch failure.statusCode {
        case 401:
            return .notAuthenticated(tracker)
        case 429:
            return .api("Limite de requêtes atteinte pour \(tracker.displayName). Réessayez dans quelques minutes.")
        default:
            return .api(failure.message)
        }
    }

    private static func accountKey(_ tracker: TrackerService) -> String {
        "account.\(tracker.rawValue)"
    }

    private static func secretKey(_ tracker: TrackerService) -> String {
        "secret.\(tracker.rawValue)"
    }
}
