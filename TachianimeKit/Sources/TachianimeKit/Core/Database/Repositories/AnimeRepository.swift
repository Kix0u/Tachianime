import Foundation
import GRDB

/// Episode counters of a normalized anime row.
struct LibraryEpisodeCounts: Hashable, Sendable {
    var total: Int
    var unseen: Int
    var downloaded: Int
}

/// Projection of one library anime with every counter needed by the Library and Updates screens.
struct LibraryAnimeSummary: Identifiable, Hashable, Sendable {
    var id: Int64
    var sourceId: String
    var url: String
    var title: String
    var thumbnailUrl: String?
    var genres: [String]
    var status: Int
    var dateAdded: Date
    var lastUpdate: Date?
    var unseenCount: Int
    var downloadedCount: Int
    var totalEpisodes: Int
    var latestEpisodeNumber: Double?
    var latestReleaseDate: Date?
    var lastSeenAt: Date?
    var lastWatchedEpisodeNumber: Double?
    var isStarted: Bool
    var isCompleted: Bool
    var isTracked: Bool
    var trackerIds: [String]
    var trackerScore: Double
    var trackerProgress: Int?
    var trackerTotal: Int?
    var categoryIds: [Int64]

    /// Identifier used by the canonical library models (`sourceId|url`).
    var legacyId: String { Anime.makeID(sourceId: sourceId, url: url) }
}

/// Reactive access to the normalized `animes` table. Observations use GRDB `ValueObservation`
/// so the Library screen refreshes on every real database change.
final class AnimeRepository: Sendable {
    private let databaseManager: DatabaseManager

    init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    // MARK: - Observation

    @MainActor
    func startObservingLibrary(
        onError: @escaping @MainActor (Error) -> Void,
        onChange: @escaping @MainActor ([LibraryAnimeSummary]) -> Void
    ) -> AnyDatabaseCancellable {
        ValueObservation
            .tracking { db in try AnimeRepository.fetchSummaries(db) }
            .start(in: databaseManager.dbQueue, onError: onError, onChange: onChange)
    }

    func librarySummaries() throws -> [LibraryAnimeSummary] {
        try databaseManager.dbQueue.read { db in
            try AnimeRepository.fetchSummaries(db)
        }
    }

    func counts(forAnimeId id: Int64) throws -> LibraryEpisodeCounts {
        try databaseManager.dbQueue.read { db in
            let total = try Int64.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM episodes WHERE animeId = ?",
                arguments: [id]
            ) ?? 0
            let unseen = try Int64.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM episodes WHERE animeId = ? AND seen = 0",
                arguments: [id]
            ) ?? 0
            let downloaded = try Int64.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM episodes WHERE animeId = ? AND downloaded = 1",
                arguments: [id]
            ) ?? 0
            return LibraryEpisodeCounts(total: Int(total), unseen: Int(unseen), downloaded: Int(downloaded))
        }
    }

    func randomLibraryAnime() throws -> LibraryAnimeSummary? {
        try librarySummaries().randomElement()
    }

    // MARK: - Mutations (delegated to the canonical library store)

    @MainActor
    @discardableResult
    func addToLibrary(_ anime: Anime, categoryId: Int64? = nil, in library: LibraryStore) throws -> Anime {
        try library.addToLibrary(anime, categoryId: categoryId)
    }

    @MainActor
    func removeFromLibrary(legacyId: String, in library: LibraryStore) {
        library.removeFromLibrary(animeId: legacyId)
    }

    @MainActor
    func updateMetadata(_ anime: Anime, in library: LibraryStore) {
        library.updateAnime(anime)
    }

    // MARK: - Fetching

    static func fetchSummaries(_ db: Database) throws -> [LibraryAnimeSummary] {
        let animeRows = try Row.fetchAll(
            db,
            sql: """
            SELECT id, sourceId, url, title, thumbnailUrl, genre, status, dateAdded, lastUpdate
            FROM animes
            WHERE favorite = 1
            """
        )
        guard !animeRows.isEmpty else { return [] }

        var base: [Int64: LibraryAnimeSummary] = [:]
        var orderedIds: [Int64] = []
        for row in animeRows {
            let id: Int64 = row["id"]
            let sourceId: String = row["sourceId"]
            let url: String = row["url"]
            let title: String = row["title"]
            let thumbnailUrl: String? = row["thumbnailUrl"]
            let genreRaw: String? = row["genre"]
            let status: Int = row["status"]
            let dateAddedMillis: Int64 = row["dateAdded"]
            let lastUpdateMillis: Int64? = row["lastUpdate"]

            let summary = LibraryAnimeSummary(
                id: id,
                sourceId: sourceId,
                url: url,
                title: title,
                thumbnailUrl: thumbnailUrl,
                genres: Self.parseGenres(genreRaw),
                status: status,
                dateAdded: Self.date(fromMilliseconds: dateAddedMillis) ?? Date(timeIntervalSince1970: 0),
                lastUpdate: lastUpdateMillis.flatMap { Self.date(fromMilliseconds: $0) },
                unseenCount: 0,
                downloadedCount: 0,
                totalEpisodes: 0,
                latestEpisodeNumber: nil,
                latestReleaseDate: nil,
                lastSeenAt: nil,
                lastWatchedEpisodeNumber: nil,
                isStarted: false,
                isCompleted: false,
                isTracked: false,
                trackerIds: [],
                trackerScore: 0,
                trackerProgress: nil,
                trackerTotal: nil,
                categoryIds: []
            )
            base[id] = summary
            orderedIds.append(id)
        }

        // Episodes
        var unseenByAnime: [Int64: Int] = [:]
        var downloadedByAnime: [Int64: Int] = [:]
        var totalByAnime: [Int64: Int] = [:]
        var latestEpisodeByAnime: [Int64: Double] = [:]
        var latestReleaseByAnime: [Int64: Int64] = [:]
        var lastWatchedEpisodeByAnime: [Int64: Double] = [:]
        var startedByAnime: Set<Int64> = []
        var episodeAnime: [Int64: Int64] = [:]

        let episodeRows = try Row.fetchAll(
            db,
            sql: "SELECT id, animeId, episodeNumber, seen, downloaded, dateFetch, dateUpload, lastSecondSeen FROM episodes"
        )
        for row in episodeRows {
            let episodeId: Int64 = row["id"]
            let animeId: Int64 = row["animeId"]
            guard base[animeId] != nil else { continue }
            let episodeNumber: Double = row["episodeNumber"]
            let seenRaw: Int64 = row["seen"]
            let downloadedRaw: Int64 = row["downloaded"]
            let dateFetchMillis: Int64 = row["dateFetch"]
            let dateUploadMillis: Int64 = row["dateUpload"]
            let lastSecondSeen: Int64 = row["lastSecondSeen"]

            episodeAnime[episodeId] = animeId
            totalByAnime[animeId, default: 0] += 1
            if let latest = latestEpisodeByAnime[animeId] {
                latestEpisodeByAnime[animeId] = max(latest, episodeNumber)
            } else {
                latestEpisodeByAnime[animeId] = episodeNumber
            }

            let effectiveRelease = dateUploadMillis > 0 ? dateUploadMillis : dateFetchMillis
            if effectiveRelease > 0 {
                if let latest = latestReleaseByAnime[animeId] {
                    latestReleaseByAnime[animeId] = max(latest, effectiveRelease)
                } else {
                    latestReleaseByAnime[animeId] = effectiveRelease
                }
            }

            if seenRaw != 0 {
                startedByAnime.insert(animeId)
                if let latest = lastWatchedEpisodeByAnime[animeId] {
                    lastWatchedEpisodeByAnime[animeId] = max(latest, episodeNumber)
                } else {
                    lastWatchedEpisodeByAnime[animeId] = episodeNumber
                }
            } else {
                unseenByAnime[animeId, default: 0] += 1
            }
            if downloadedRaw != 0 {
                downloadedByAnime[animeId, default: 0] += 1
            }
            if lastSecondSeen > 0 {
                startedByAnime.insert(animeId)
            }
        }

        // History (last seen date per anime)
        var lastSeenByAnime: [Int64: Int64] = [:]
        let historyRows = try Row.fetchAll(db, sql: "SELECT episodeId, lastSeen FROM library_history")
        for row in historyRows {
            let episodeId: Int64 = row["episodeId"]
            let lastSeenMillis: Int64? = row["lastSeen"]
            guard let lastSeenMillis, lastSeenMillis > 0, let animeId = episodeAnime[episodeId] else { continue }
            if let current = lastSeenByAnime[animeId] {
                lastSeenByAnime[animeId] = max(current, lastSeenMillis)
            } else {
                lastSeenByAnime[animeId] = lastSeenMillis
            }
        }

        // Tracks
        var trackerIdsByAnime: [Int64: [String]] = [:]
        var scoreSumByAnime: [Int64: Double] = [:]
        var scoreCountByAnime: [Int64: Int] = [:]
        var trackerProgressByAnime: [Int64: Int] = [:]
        var trackerTotalByAnime: [Int64: Int] = [:]
        let trackRows = try Row.fetchAll(
            db,
            sql: "SELECT animeId, trackerId, score, lastEpisodeSeen, totalEpisodes FROM tracks ORDER BY id ASC"
        )
        for row in trackRows {
            let animeId: Int64 = row["animeId"]
            guard base[animeId] != nil else { continue }
            let trackerId: String = row["trackerId"]
            let score: Double = row["score"]
            let lastEpisodeSeen: Int64 = row["lastEpisodeSeen"]
            let totalEpisodes: Int64? = row["totalEpisodes"]

            var services = trackerIdsByAnime[animeId] ?? []
            if !services.contains(trackerId) {
                services.append(trackerId)
                trackerIdsByAnime[animeId] = services
            }
            if score > 0 {
                scoreSumByAnime[animeId, default: 0] += score
                scoreCountByAnime[animeId, default: 0] += 1
            }
            let progress = Int(lastEpisodeSeen)
            if let current = trackerProgressByAnime[animeId] {
                trackerProgressByAnime[animeId] = max(current, progress)
            } else {
                trackerProgressByAnime[animeId] = progress
            }
            if let totalEpisodes {
                let total = Int(totalEpisodes)
                if let current = trackerTotalByAnime[animeId] {
                    trackerTotalByAnime[animeId] = max(current, total)
                } else {
                    trackerTotalByAnime[animeId] = total
                }
            }
        }

        // Category assignments
        var categoriesByAnime: [Int64: [Int64]] = [:]
        let relationRows = try Row.fetchAll(db, sql: "SELECT animeId, categoryId FROM animes_categories")
        for row in relationRows {
            let animeId: Int64 = row["animeId"]
            let categoryId: Int64 = row["categoryId"]
            guard base[animeId] != nil else { continue }
            categoriesByAnime[animeId, default: []].append(categoryId)
        }

        // Assemble
        var result: [LibraryAnimeSummary] = []
        result.reserveCapacity(orderedIds.count)
        for id in orderedIds {
            guard var summary = base[id] else { continue }
            let total = totalByAnime[id] ?? 0
            let unseen = unseenByAnime[id] ?? 0
            summary.totalEpisodes = total
            summary.unseenCount = unseen
            summary.downloadedCount = downloadedByAnime[id] ?? 0
            summary.latestEpisodeNumber = latestEpisodeByAnime[id]
            summary.latestReleaseDate = latestReleaseByAnime[id].flatMap { Self.date(fromMilliseconds: $0) }
            summary.lastSeenAt = lastSeenByAnime[id].flatMap { Self.date(fromMilliseconds: $0) }
            summary.lastWatchedEpisodeNumber = lastWatchedEpisodeByAnime[id]
            summary.isStarted = startedByAnime.contains(id)
            summary.isCompleted = total > 0 && unseen == 0
            let trackerIds = trackerIdsByAnime[id] ?? []
            summary.trackerIds = trackerIds
            summary.isTracked = !trackerIds.isEmpty
            let scoreCount = scoreCountByAnime[id] ?? 0
            summary.trackerScore = scoreCount > 0 ? (scoreSumByAnime[id] ?? 0) / Double(scoreCount) : 0
            summary.trackerProgress = trackerProgressByAnime[id]
            summary.trackerTotal = trackerTotalByAnime[id]
            summary.categoryIds = (categoriesByAnime[id] ?? []).sorted()
            result.append(summary)
        }

        return result.sorted { lhs, rhs in
            let comparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if comparison == .orderedSame { return lhs.id < rhs.id }
            return comparison == .orderedAscending
        }
    }

    // MARK: - Helpers

    static func parseGenres(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return [] }
        if raw.hasPrefix("[") {
            if let data = raw.data(using: .utf8), let decoded = try? JSONDecoder().decode([String].self, from: data) {
                return decoded
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func date(fromMilliseconds value: Int64) -> Date? {
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(value) / 1000)
    }
}
