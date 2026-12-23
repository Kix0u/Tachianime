import Foundation
import GRDB

/// Mirrors the canonical library rows into the normalized GRDB tables (`animes`, `episodes`,
/// `categories`, `animes_categories`, `library_history`, `tracks`, `extension_repos`,
/// `installed_extensions`, `merged_animes`, `saved_searches`).
///
/// Called from `LibraryStore.reload()` after every library change. The reconciliation runs in a
/// single write transaction so GRDB `ValueObservation` observers receive one consistent update.
enum LibraryProjection {
    static func sync(
        databaseManager: DatabaseManager,
        database: AppDatabase,
        animes: [Anime],
        episodes: [Episode],
        categories: [Category],
        history: [HistoryEntry],
        trackerLinks: [TrackerLink]
    ) {
        do {
            let repositories = try database.fetchRepositories()
            let extensions = try database.fetchExtensions()
            let savedSearches = try database.fetchSavedSearches()
            try databaseManager.dbQueue.write { db in
                try reconcile(
                    db: db,
                    animes: animes,
                    episodes: episodes,
                    categories: categories,
                    history: history,
                    trackerLinks: trackerLinks,
                    repositories: repositories,
                    extensions: extensions,
                    savedSearches: savedSearches
                )
            }
        } catch {
            print("[Tachianime] Library projection failed: \(error)")
        }
    }

    // MARK: - Reconciliation

    private static func reconcile(
        db: Database,
        animes: [Anime],
        episodes: [Episode],
        categories: [Category],
        history: [HistoryEntry],
        trackerLinks: [TrackerLink],
        repositories: [RepositoryRecord],
        extensions: [InstalledExtension],
        savedSearches: [SavedSearch]
    ) throws {
        let nowMs = milliseconds(Date())

        // 1. Categories
        let validCategories = categories.compactMap { category -> (id: Int64, category: Category)? in
            guard let id = category.id else { return nil }
            return (id, category)
        }
        if validCategories.isEmpty {
            try db.execute(sql: "DELETE FROM categories")
            try db.execute(
                sql: "INSERT OR IGNORE INTO categories (id, name, sort, flags, hidden) VALUES (?, ?, 0, 1, 0)",
                arguments: [DatabaseManager.defaultCategoryId, DatabaseManager.defaultCategoryName]
            )
        } else {
            let categoryIds = validCategories.map { $0.id }
            let placeholders = Array(repeating: "?", count: categoryIds.count).joined(separator: ",")
            try db.execute(
                sql: "DELETE FROM categories WHERE id NOT IN (\(placeholders))",
                arguments: int64Arguments(categoryIds)
            )
            for entry in validCategories {
                try db.execute(
                    sql: """
                    INSERT INTO categories (id, name, sort, flags, hidden)
                    VALUES (?, ?, ?, ?, 0)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, sort = excluded.sort, flags = excluded.flags
                    """,
                    arguments: [entry.id, entry.category.name, entry.category.sortOrder, entry.category.isDefault ? 1 : 0]
                )
            }
        }
        let storedCategoryIds = Set(try Int64.fetchAll(db, sql: "SELECT id FROM categories"))

        // 2. Animes
        var legacyAnimesById: [String: Anime] = [:]
        var animeIdByLegacyId: [String: Int64] = [:]
        var newlyInsertedAnimeIds: Set<Int64> = []
        for anime in animes {
            legacyAnimesById[anime.id] = anime
            let genreJson = encodeGenres(anime.genres)
            let statusValue = animeStatusValue(anime.status)
            let favoriteValue = anime.inLibrary ? 1 : 0
            let lastUpdateValue = millisecondsOrNil(anime.lastUpdated)
            let viewerFlags = (anime.pinned ? 1 : 0) | (anime.favorite ? 2 : 0)
            let dateAddedValue = milliseconds(anime.dateAdded ?? Date())

            if let row = try Row.fetchOne(
                db,
                sql: "SELECT id FROM animes WHERE sourceId = ? AND url = ?",
                arguments: [anime.sourceId, anime.url]
            ) {
                let id: Int64 = row["id"]
                try db.execute(
                    sql: """
                    UPDATE animes
                    SET title = ?, description = ?, genre = ?, status = ?, thumbnailUrl = ?, favorite = ?, lastUpdate = ?, viewerFlags = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        anime.title,
                        anime.description,
                        genreJson,
                        statusValue,
                        anime.thumbnail,
                        favoriteValue,
                        lastUpdateValue,
                        viewerFlags,
                        id
                    ]
                )
                animeIdByLegacyId[anime.id] = id
            } else {
                try db.execute(
                    sql: """
                    INSERT INTO animes (sourceId, url, title, artist, author, description, genre, status, thumbnailUrl, favorite,
                                        lastUpdate, nextUpdate, initialized, viewerFlags, episodeFlags, coverLastModified,
                                        dateAdded, updateStrategy, calculateInterval)
                    VALUES (?, ?, ?, NULL, NULL, ?, ?, ?, ?, ?, ?, NULL, 1, ?, 0, 0, ?, 0, 0)
                    """,
                    arguments: [
                        anime.sourceId,
                        anime.url,
                        anime.title,
                        anime.description,
                        genreJson,
                        statusValue,
                        anime.thumbnail,
                        favoriteValue,
                        lastUpdateValue,
                        viewerFlags,
                        dateAddedValue
                    ]
                )
                if let inserted = try Row.fetchOne(
                    db,
                    sql: "SELECT id FROM animes WHERE sourceId = ? AND url = ?",
                    arguments: [anime.sourceId, anime.url]
                ) {
                    let id: Int64 = inserted["id"]
                    animeIdByLegacyId[anime.id] = id
                    newlyInsertedAnimeIds.insert(id)
                }
            }
        }
        if animeIdByLegacyId.isEmpty {
            try db.execute(sql: "DELETE FROM animes")
        } else {
            let ids = Array(animeIdByLegacyId.values)
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
            try db.execute(
                sql: "DELETE FROM animes WHERE id NOT IN (\(placeholders))",
                arguments: int64Arguments(ids)
            )
        }

        // Category assignments
        try db.execute(sql: "DELETE FROM animes_categories")
        for (legacyId, animeId) in animeIdByLegacyId {
            guard let anime = legacyAnimesById[legacyId],
                  let categoryId = anime.categoryId,
                  storedCategoryIds.contains(categoryId) else { continue }
            try db.execute(
                sql: "INSERT OR IGNORE INTO animes_categories (animeId, categoryId) VALUES (?, ?)",
                arguments: [animeId, categoryId]
            )
        }

        // 3. Episodes
        var episodeIdByLegacyId: [String: Int64] = [:]
        for episode in episodes {
            guard let animeId = animeIdByLegacyId[episode.animeId],
                  let anime = legacyAnimesById[episode.animeId] else { continue }
            let trimmedTitle = (episode.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedTitle.isEmpty ? "Épisode \(displayNumber(episode.number))" : trimmedTitle
            let dateUploadValue = millisecondsOrZero(episode.dateUpload)
            let seenValue = episode.seen ? 1 : 0
            let bookmarkValue = episode.bookmark ? 1 : 0
            let downloadedValue = episode.downloaded ? 1 : 0
            let lastSecondSeen = max(0, Int64(episode.lastPosition.rounded()))
            let totalSeconds = max(0, Int64(episode.duration.rounded()))
            let animeDateAdded = milliseconds(anime.dateAdded ?? Date())

            if let row = try Row.fetchOne(
                db,
                sql: "SELECT id, dateFetch, dateUpload FROM episodes WHERE animeId = ? AND url = ?",
                arguments: [animeId, episode.url]
            ) {
                let id: Int64 = row["id"]
                let existingFetch: Int64 = row["dateFetch"]
                let existingUpload: Int64 = row["dateUpload"]
                // Never overwrite an existing non-zero upload date with an unknown (0) value.
                let dateUploadFinal = dateUploadValue > 0 ? dateUploadValue : existingUpload
                let fallbackFetch = dateUploadValue > 0 ? min(dateUploadValue, nowMs) : animeDateAdded
                let dateFetchFinal = existingFetch > 0 ? existingFetch : fallbackFetch
                try db.execute(
                    sql: """
                    UPDATE episodes
                    SET name = ?, scanlator = ?, seen = ?, bookmark = ?, lastSecondSeen = ?, totalSeconds = ?,
                        episodeNumber = ?, sourceOrder = ?, dateFetch = ?, dateUpload = ?, lastModifiedAt = ?, downloaded = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        name,
                        episode.scanlator,
                        seenValue,
                        bookmarkValue,
                        lastSecondSeen,
                        totalSeconds,
                        episode.number,
                        episode.sortOrder,
                        dateFetchFinal,
                        dateUploadFinal,
                        nowMs,
                        downloadedValue,
                        id
                    ]
                )
                episodeIdByLegacyId[episode.id] = id
            } else {
                let fallbackFetch = dateUploadValue > 0 ? min(dateUploadValue, nowMs) : animeDateAdded
                // Episodes already present when an anime is first mirrored must not appear as updates;
                // episodes fetched later get the current fetch time so `dateFetch > dateAdded`.
                let dateFetchValue = newlyInsertedAnimeIds.contains(animeId) ? fallbackFetch : nowMs
                try db.execute(
                    sql: """
                    INSERT INTO episodes (animeId, url, name, scanlator, seen, bookmark, lastSecondSeen, totalSeconds,
                                          episodeNumber, sourceOrder, dateFetch, dateUpload, lastModifiedAt, downloaded)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        animeId,
                        episode.url,
                        name,
                        episode.scanlator,
                        seenValue,
                        bookmarkValue,
                        lastSecondSeen,
                        totalSeconds,
                        episode.number,
                        episode.sortOrder,
                        dateFetchValue,
                        dateUploadValue,
                        nowMs,
                        downloadedValue
                    ]
                )
                if let inserted = try Row.fetchOne(
                    db,
                    sql: "SELECT id FROM episodes WHERE animeId = ? AND url = ?",
                    arguments: [animeId, episode.url]
                ) {
                    let id: Int64 = inserted["id"]
                    episodeIdByLegacyId[episode.id] = id
                }
            }
        }
        if episodeIdByLegacyId.isEmpty {
            try db.execute(sql: "DELETE FROM episodes")
        } else {
            let ids = Array(episodeIdByLegacyId.values)
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
            try db.execute(
                sql: "DELETE FROM episodes WHERE id NOT IN (\(placeholders))",
                arguments: int64Arguments(ids)
            )
        }

        // 4. History
        var historyLastSeen: [Int64: Int64] = [:]
        var historyTimeSeen: [Int64: Int64] = [:]
        func addHistoryPoint(episodeId: Int64, lastSeen: Int64, timeSeen: Int64) {
            guard lastSeen > 0 else { return }
            if let existing = historyLastSeen[episodeId], existing >= lastSeen { return }
            historyLastSeen[episodeId] = lastSeen
            historyTimeSeen[episodeId] = max(0, timeSeen)
        }
        for entry in history {
            guard let episodeId = episodeIdByLegacyId[entry.episodeId] else { continue }
            addHistoryPoint(
                episodeId: episodeId,
                lastSeen: milliseconds(entry.watchedAt),
                timeSeen: Int64(max(0, entry.position).rounded())
            )
        }
        for episode in episodes {
            guard let lastSeenAt = episode.lastSeenAt, let episodeId = episodeIdByLegacyId[episode.id] else { continue }
            addHistoryPoint(
                episodeId: episodeId,
                lastSeen: milliseconds(lastSeenAt),
                timeSeen: Int64(max(0, episode.lastPosition).rounded())
            )
        }
        try db.execute(sql: "DELETE FROM library_history")
        for (episodeId, lastSeen) in historyLastSeen {
            try db.execute(
                sql: "INSERT INTO library_history (episodeId, lastSeen, timeSeen) VALUES (?, ?, ?)",
                arguments: [episodeId, lastSeen, historyTimeSeen[episodeId] ?? 0]
            )
        }

        // 5. Tracks
        try db.execute(sql: "DELETE FROM tracks")
        for link in trackerLinks {
            guard let animeId = animeIdByLegacyId[link.animeId] else { continue }
            try db.execute(
                sql: """
                INSERT INTO tracks (animeId, trackerId, remoteId, libraryId, title, lastEpisodeSeen, totalEpisodes, status, score,
                                    remoteUrl, startDate, finishDate)
                VALUES (?, ?, ?, NULL, ?, ?, ?, ?, ?, NULL, ?, ?)
                """,
                arguments: [
                    animeId,
                    link.tracker.rawValue,
                    link.remoteId,
                    link.remoteTitle,
                    link.progress,
                    link.totalEpisodes,
                    trackerStatusValue(link.status),
                    link.score,
                    millisecondsOrNil(link.startDate),
                    millisecondsOrNil(link.finishDate)
                ]
            )
        }

        // 6. Merged animes — per-source settings (info source, updates, downloads, priority) are kept
        // across reconciliations so the merge settings edited by the user survive every reload.
        var preservedMergedSettings: [String: (isInfoSource: Bool, getEpisodeUpdates: Bool, downloadChapters: Bool, priority: Int)] = [:]
        let existingMergedRows = try Row.fetchAll(
            db,
            sql: """
            SELECT m.isInfoSource AS isInfoSource, m.getEpisodeUpdates AS getEpisodeUpdates,
                   m.downloadChapters AS downloadChapters, m.priority AS priority,
                   p.sourceId AS primarySourceId, p.url AS primaryUrl,
                   c.sourceId AS secondarySourceId, c.url AS secondaryUrl
            FROM merged_animes m
            JOIN animes p ON p.id = m.mergeId
            JOIN animes c ON c.id = m.animeId
            """
        )
        for row in existingMergedRows {
            let primarySource: String = row["primarySourceId"]
            let primaryURL: String = row["primaryUrl"]
            let secondarySource: String = row["secondarySourceId"]
            let secondaryURL: String = row["secondaryUrl"]
            let key = Anime.makeID(sourceId: primarySource, url: primaryURL) + "|" + Anime.makeID(sourceId: secondarySource, url: secondaryURL)
            let info: Bool = row["isInfoSource"]
            let updates: Bool = row["getEpisodeUpdates"]
            let downloads: Bool = row["downloadChapters"]
            let priority: Int64 = row["priority"]
            preservedMergedSettings[key] = (info, updates, downloads, Int(priority))
        }
        try db.execute(sql: "DELETE FROM merged_animes")
        var mergedPriority = 0
        for anime in animes {
            guard let primaryLegacyId = anime.mergedInto,
                  let mergeId = animeIdByLegacyId[primaryLegacyId] else { continue }
            let animeId = animeIdByLegacyId[anime.id]
            let saved = preservedMergedSettings[primaryLegacyId + "|" + anime.id]
            let priority = saved?.priority ?? mergedPriority
            try db.execute(
                sql: """
                INSERT INTO merged_animes (mergeId, animeId, animeUrl, animeSourceId, isInfoSource, getEpisodeUpdates, downloadChapters, priority)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    mergeId,
                    animeId,
                    anime.url,
                    anime.sourceId,
                    saved?.isInfoSource ?? false,
                    saved?.getEpisodeUpdates ?? true,
                    saved?.downloadChapters ?? false,
                    priority
                ]
            )
            mergedPriority += 1
        }

        // 7. Extension repositories
        try db.execute(sql: "DELETE FROM extension_repos")
        for repository in repositories {
            let shortName = repository.name.split(separator: " ").first.map(String.init) ?? repository.name
            try db.execute(
                sql: "INSERT OR REPLACE INTO extension_repos (baseUrl, name, shortName, website, signingKeyFingerprint) VALUES (?, ?, ?, NULL, NULL)",
                arguments: [repository.url, repository.name, shortName]
            )
        }

        // 8. Installed extensions
        try db.execute(sql: "DELETE FROM installed_extensions")
        for ext in extensions {
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO installed_extensions (pkgName, name, versionName, versionCode, lang, isNsfw, apkPath, iconPath, isEnabled)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    ext.packageName ?? ext.id,
                    ext.name,
                    ext.version,
                    Int64(ext.versionCode ?? 0),
                    ext.lang,
                    ext.nsfw ? 1 : 0,
                    ext.apkPath,
                    ext.icon,
                    ext.enabled ? 1 : 0
                ]
            )
        }

        // 9. Saved searches
        let maxExistingSearchId = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(id), 0) FROM saved_searches") ?? 0
        var nextSearchId = maxExistingSearchId
        try db.execute(sql: "DELETE FROM saved_searches")
        for search in savedSearches {
            let id: Int64
            if let existingId = search.id {
                id = existingId
            } else {
                nextSearchId += 1
                id = nextSearchId
            }
            let filtersJson: String
            if let data = try? JSONEncoder().encode(search.filters), let text = String(data: data, encoding: .utf8) {
                filtersJson = text
            } else {
                filtersJson = "{}"
            }
            try db.execute(
                sql: "INSERT OR REPLACE INTO saved_searches (id, sourceId, name, query, filtersJson) VALUES (?, ?, ?, ?, ?)",
                arguments: [id, search.extensionId, search.name, search.query, filtersJson]
            )
        }
    }

    // MARK: - Value mapping

    private static func animeStatusValue(_ status: AnimeStatus) -> Int {
        switch status {
        case .ongoing: return 0
        case .completed: return 1
        case .hiatus: return 2
        case .cancelled: return 3
        case .unknown: return 4
        }
    }

    private static func trackerStatusValue(_ status: TrackerStatus) -> Int {
        switch status {
        case .current: return 0
        case .planning: return 1
        case .completed: return 2
        case .dropped: return 3
        case .paused: return 4
        case .repeating: return 5
        }
    }

    private static func displayNumber(_ number: Double) -> String {
        if number.rounded() == number {
            return String(Int(number))
        }
        return String(format: "%.1f", number)
    }

    private static func encodeGenres(_ genres: [String]) -> String {
        if let data = try? JSONEncoder().encode(genres), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "[]"
    }

    // MARK: - Time helpers

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func millisecondsOrZero(_ date: Date?) -> Int64 {
        guard let date else { return 0 }
        return milliseconds(date)
    }

    private static func millisecondsOrNil(_ date: Date?) -> Int64? {
        guard let date else { return nil }
        let value = milliseconds(date)
        return value > 0 ? value : nil
    }

    // MARK: - SQL helpers

    private static func int64Arguments(_ ids: [Int64]) -> StatementArguments {
        var values: [(any DatabaseValueConvertible)?] = []
        values.reserveCapacity(ids.count)
        for id in ids {
            values.append(id)
        }
        return StatementArguments(values)
    }
}
