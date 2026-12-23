import Foundation
import GRDB

/// One newly fetched episode of a library anime.
struct LibraryUpdateItem: Identifiable, Hashable, Sendable {
    var id: Int64
    var animeId: Int64
    var animeTitle: String
    var thumbnailUrl: String?
    var episodeName: String
    var episodeNumber: Double
    var date: Date
    var seen: Bool
    var downloaded: Bool
    var sourceId: String
    var url: String
    var episodeUrl: String
    var scanlator: String?

    var legacyAnimeId: String { Anime.makeID(sourceId: sourceId, url: url) }
    var legacyEpisodeId: String { Episode.makeID(animeId: legacyAnimeId, url: episodeUrl) }
}

/// Updates grouped under the start of their day.
struct LibraryUpdateGroup: Identifiable, Hashable, Sendable {
    var id: Date
    var day: Date
    var items: [LibraryUpdateItem]
}

/// Reactive chronological feed of new episodes grouped by day.
final class UpdatesRepository: Sendable {
    private let databaseManager: DatabaseManager
    private static let defaultLimit = 300

    init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    // MARK: - Observation

    @MainActor
    func startObservingUpdates(
        onError: @escaping @MainActor (Error) -> Void,
        onChange: @escaping @MainActor ([LibraryUpdateItem]) -> Void
    ) -> AnyDatabaseCancellable {
        let limit = Self.defaultLimit
        return ValueObservation
            .tracking { db in try UpdatesRepository.fetchUpdates(db, limit: limit) }
            .start(in: databaseManager.dbQueue, onError: onError, onChange: onChange)
    }

    func updates(limit: Int = 300) throws -> [LibraryUpdateItem] {
        try databaseManager.dbQueue.read { db in
            try Self.fetchUpdates(db, limit: limit)
        }
    }

    // MARK: - Grouping

    static func groupedByDay(_ items: [LibraryUpdateItem], calendar: Calendar = .current) -> [LibraryUpdateGroup] {
        var buckets: [Date: [LibraryUpdateItem]] = [:]
        for item in items {
            let day = calendar.startOfDay(for: item.date)
            buckets[day, default: []].append(item)
        }
        return buckets.keys.sorted(by: >).map { day in
            let sortedItems = (buckets[day] ?? []).sorted { lhs, rhs in
                if lhs.date == rhs.date { return lhs.id > rhs.id }
                return lhs.date > rhs.date
            }
            return LibraryUpdateGroup(id: day, day: day, items: sortedItems)
        }
    }

    // MARK: - Fetching

    static func fetchUpdates(_ db: Database, limit: Int) throws -> [LibraryUpdateItem] {
        let safeLimit = max(1, limit)
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT e.id AS id,
                   e.animeId AS animeId,
                   a.title AS animeTitle,
                   a.thumbnailUrl AS thumbnailUrl,
                   e.name AS episodeName,
                   e.episodeNumber AS episodeNumber,
                   e.seen AS seen,
                   e.downloaded AS downloaded,
                   a.sourceId AS sourceId,
                   a.url AS animeUrl,
                   e.url AS episodeUrl,
                   e.scanlator AS scanlator,
                   CASE WHEN e.dateUpload > 0 THEN e.dateUpload ELSE e.dateFetch END AS effectiveDate
            FROM episodes e
            JOIN animes a ON a.id = e.animeId
            WHERE a.favorite = 1 AND e.dateFetch > a.dateAdded AND e.dateFetch > 0
            ORDER BY effectiveDate DESC, e.id DESC
            LIMIT ?
            """,
            arguments: [safeLimit]
        )
        var items: [LibraryUpdateItem] = []
        items.reserveCapacity(rows.count)
        for row in rows {
            let effectiveMillis: Int64 = row["effectiveDate"]
            guard effectiveMillis > 0 else { continue }
            let id: Int64 = row["id"]
            let animeId: Int64 = row["animeId"]
            let animeTitle: String = row["animeTitle"]
            let thumbnailUrl: String? = row["thumbnailUrl"]
            let episodeName: String = row["episodeName"]
            let episodeNumber: Double = row["episodeNumber"]
            let seenRaw: Int64 = row["seen"]
            let downloadedRaw: Int64 = row["downloaded"]
            let sourceId: String = row["sourceId"]
            let animeUrl: String = row["animeUrl"]
            let episodeUrl: String = row["episodeUrl"]
            let scanlator: String? = row["scanlator"]
            let date = Date(timeIntervalSince1970: Double(effectiveMillis) / 1000)
            items.append(
                LibraryUpdateItem(
                    id: id,
                    animeId: animeId,
                    animeTitle: animeTitle,
                    thumbnailUrl: thumbnailUrl,
                    episodeName: episodeName,
                    episodeNumber: episodeNumber,
                    date: date,
                    seen: seenRaw != 0,
                    downloaded: downloadedRaw != 0,
                    sourceId: sourceId,
                    url: animeUrl,
                    episodeUrl: episodeUrl,
                    scanlator: scanlator
                )
            )
        }
        return items
    }
}
