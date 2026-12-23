import Foundation
import GRDB

/// Input for `EpisodeRepository.upsertEpisodes(_:)`. Dates are epoch milliseconds; 0 means unknown.
struct EpisodeUpsert: Sendable {
    var animeId: Int64
    var url: String
    var name: String
    var scanlator: String?
    var seen: Bool
    var bookmark: Bool
    var lastSecondSeen: Int64
    var totalSeconds: Int64
    var episodeNumber: Double
    var sourceOrder: Int
    var dateFetch: Int64
    var dateUpload: Int64
    var downloaded: Bool
}

/// Episode mutations on the normalized table plus bridges to the canonical library store.
final class EpisodeRepository: Sendable {
    private let databaseManager: DatabaseManager

    init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    // MARK: - Upsert

    /// Inserts or updates episodes. An existing non-zero `dateUpload` is never overwritten when the
    /// incoming value is 0, and an existing fetch date is preserved on updates.
    func upsertEpisodes(_ items: [EpisodeUpsert]) throws {
        guard !items.isEmpty else { return }
        let now = Self.currentMilliseconds()
        try databaseManager.dbQueue.write { db in
            for item in items {
                if let existing = try Row.fetchOne(
                    db,
                    sql: "SELECT id, dateFetch, dateUpload FROM episodes WHERE animeId = ? AND url = ?",
                    arguments: [item.animeId, item.url]
                ) {
                    let id: Int64 = existing["id"]
                    let existingFetch: Int64 = existing["dateFetch"]
                    let existingUpload: Int64 = existing["dateUpload"]
                    let dateFetch = item.dateFetch > 0 ? item.dateFetch : existingFetch
                    let dateUpload = item.dateUpload > 0 ? item.dateUpload : existingUpload
                    try db.execute(
                        sql: """
                        UPDATE episodes
                        SET name = ?, scanlator = ?, seen = ?, bookmark = ?, lastSecondSeen = ?, totalSeconds = ?,
                            episodeNumber = ?, sourceOrder = ?, dateFetch = ?, dateUpload = ?, lastModifiedAt = ?, downloaded = ?
                        WHERE id = ?
                        """,
                        arguments: [
                            item.name,
                            item.scanlator,
                            item.seen ? 1 : 0,
                            item.bookmark ? 1 : 0,
                            max(0, item.lastSecondSeen),
                            max(0, item.totalSeconds),
                            item.episodeNumber,
                            item.sourceOrder,
                            dateFetch,
                            dateUpload,
                            now,
                            item.downloaded ? 1 : 0,
                            id
                        ]
                    )
                } else {
                    let dateFetch = item.dateFetch > 0 ? item.dateFetch : now
                    let dateUpload = max(0, item.dateUpload)
                    try db.execute(
                        sql: """
                        INSERT INTO episodes (animeId, url, name, scanlator, seen, bookmark, lastSecondSeen, totalSeconds,
                                              episodeNumber, sourceOrder, dateFetch, dateUpload, lastModifiedAt, downloaded)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            item.animeId,
                            item.url,
                            item.name,
                            item.scanlator,
                            item.seen ? 1 : 0,
                            item.bookmark ? 1 : 0,
                            max(0, item.lastSecondSeen),
                            max(0, item.totalSeconds),
                            item.episodeNumber,
                            item.sourceOrder,
                            dateFetch,
                            dateUpload,
                            now,
                            item.downloaded ? 1 : 0
                        ]
                    )
                }
            }
        }
    }

    // MARK: - Direct updates

    func updateDownloaded(episodeId: Int64, downloaded: Bool) throws {
        let now = Self.currentMilliseconds()
        try databaseManager.dbQueue.write { db in
            try db.execute(
                sql: "UPDATE episodes SET downloaded = ?, lastModifiedAt = ? WHERE id = ?",
                arguments: [downloaded ? 1 : 0, now, episodeId]
            )
        }
    }

    func updatePlaybackPosition(episodeId: Int64, position: Double, duration: Double) throws {
        let seconds = Int64(max(0, position).rounded())
        let total = Int64(max(0, duration).rounded())
        let now = Self.currentMilliseconds()
        try databaseManager.dbQueue.write { db in
            try db.execute(
                sql: """
                UPDATE episodes
                SET lastSecondSeen = ?,
                    totalSeconds = CASE WHEN ? > 0 THEN ? ELSE totalSeconds END,
                    lastModifiedAt = ?
                WHERE id = ?
                """,
                arguments: [seconds, total, total, now, episodeId]
            )
        }
    }

    // MARK: - Seen / bookmark (bridged to the canonical store)

    @MainActor
    func setSeen(episodeId: Int64, seen: Bool, in library: LibraryStore) throws {
        guard let legacyId = try legacyEpisodeId(forEpisodeId: episodeId) else { return }
        library.setEpisodeSeen(episodeId: legacyId, seen: seen)
    }

    @MainActor
    func setSeen(episodeIds: Set<Int64>, seen: Bool, in library: LibraryStore) {
        guard !episodeIds.isEmpty else { return }
        let legacyIds = (try? legacyEpisodeIds(forEpisodeIds: Array(episodeIds))) ?? []
        guard !legacyIds.isEmpty else { return }
        library.setEpisodesSeen(episodeIds: Set(legacyIds), seen: seen)
    }

    @MainActor
    func setSeen(animeIds: [Int64], seen: Bool, in library: LibraryStore) {
        guard !animeIds.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: animeIds.count).joined(separator: ",")
        let arguments = Self.int64Arguments(animeIds)
        let rows = (try? databaseManager.dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT a.sourceId AS sourceId, a.url AS animeUrl, e.url AS episodeUrl
                FROM episodes e
                JOIN animes a ON a.id = e.animeId
                WHERE e.animeId IN (\(placeholders))
                """,
                arguments: arguments
            )
        }) ?? []
        let legacyIds = rows.map { row -> String in
            let sourceId: String = row["sourceId"]
            let animeUrl: String = row["animeUrl"]
            let episodeUrl: String = row["episodeUrl"]
            let legacyAnimeId = Anime.makeID(sourceId: sourceId, url: animeUrl)
            return Episode.makeID(animeId: legacyAnimeId, url: episodeUrl)
        }
        guard !legacyIds.isEmpty else { return }
        library.setEpisodesSeen(episodeIds: Set(legacyIds), seen: seen)
    }

    @MainActor
    func savePlayback(episodeId: Int64, position: Double, duration: Double, in library: LibraryStore) {
        if let legacyId = try? legacyEpisodeId(forEpisodeId: episodeId) {
            library.updatePlayback(episodeId: legacyId, position: position, duration: duration)
        }
        try? updatePlaybackPosition(episodeId: episodeId, position: position, duration: duration)
    }

    @MainActor
    func setBookmark(episodeId: Int64, bookmark: Bool, in library: LibraryStore) throws {
        guard let legacyId = try legacyEpisodeId(forEpisodeId: episodeId) else { return }
        guard var stored = library.episode(id: legacyId) else { return }
        stored.bookmark = bookmark
        try library.database.saveEpisode(stored)
        library.reload()
    }

    // MARK: - Legacy identifier resolution

    private func legacyEpisodeId(forEpisodeId id: Int64) throws -> String? {
        try legacyEpisodeIds(forEpisodeIds: [id]).first
    }

    private func legacyEpisodeIds(forEpisodeIds ids: [Int64]) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let arguments = Self.int64Arguments(ids)
        return try databaseManager.dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT a.sourceId AS sourceId, a.url AS animeUrl, e.url AS episodeUrl
                FROM episodes e
                JOIN animes a ON a.id = e.animeId
                WHERE e.id IN (\(placeholders))
                """,
                arguments: arguments
            )
            return rows.map { row in
                let sourceId: String = row["sourceId"]
                let animeUrl: String = row["animeUrl"]
                let episodeUrl: String = row["episodeUrl"]
                let legacyAnimeId = Anime.makeID(sourceId: sourceId, url: animeUrl)
                return Episode.makeID(animeId: legacyAnimeId, url: episodeUrl)
            }
        }
    }

    // MARK: - Helpers

    private static func currentMilliseconds() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    private static func int64Arguments(_ ids: [Int64]) -> StatementArguments {
        var values: [(any DatabaseValueConvertible)?] = []
        values.reserveCapacity(ids.count)
        for id in ids {
            values.append(id)
        }
        return StatementArguments(values)
    }
}
