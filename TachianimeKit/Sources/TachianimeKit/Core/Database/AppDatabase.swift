import Foundation
import GRDB

/// Local SQLite database backed by GRDB. Every read and write goes through `dbQueue`.
final class AppDatabase: @unchecked Sendable {
    let dbQueue: DatabaseQueue

    // MARK: - Lifecycle

    /// Opens the on-device database. Falls back to an in-memory database if the file cannot be opened.
    static func makeDefault() -> AppDatabase {
        do {
            let baseURL = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let directory = baseURL.appendingPathComponent("Tachianime", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fileURL = directory.appendingPathComponent("tachianime.sqlite")
            return try AppDatabase(path: fileURL.path)
        } catch {
            print("[Tachianime] Unable to open the on-device database: \(error). Falling back to an in-memory database.")
            return try! AppDatabase(inMemory: true)
        }
    }

    init(path: String) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.journalMode = .wal
        configuration.label = "Tachianime"
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        try AppMigrations.migrate(queue)
        self.dbQueue = queue
    }

    init(inMemory: Bool) throws {
        _ = inMemory
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.label = "Tachianime.inMemory"
        let queue = try DatabaseQueue(configuration: configuration)
        try AppMigrations.migrate(queue)
        self.dbQueue = queue
    }

    /// Removes every row. The schema and migrations are kept.
    func wipeAll() throws {
        try dbQueue.write { db in
            for table in AppMigrations.tableNames {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }

    // MARK: - Anime

    func fetchAnime(id: String) throws -> Anime? {
        try dbQueue.read { db in
            try Anime.fetchOne(db, key: id)
        }
    }

    func fetchAllAnime() throws -> [Anime] {
        try dbQueue.read { db in
            try Anime.fetchAll(db)
        }
    }

    func fetchLibraryAnime() throws -> [Anime] {
        try dbQueue.read { db in
            try Anime
                .filter(sql: "inLibrary = ? AND mergedInto IS NULL", arguments: [true])
                .fetchAll(db)
        }
    }

    func saveAnime(_ anime: Anime) throws {
        try dbQueue.write { db in
            try anime.save(db)
        }
    }

    func deleteAnime(id: String) throws {
        try dbQueue.write { db in
            // Merged children become standalone library entries instead of pointing to a deleted row.
            try db.execute(sql: "UPDATE anime SET mergedInto = NULL, inLibrary = 1 WHERE mergedInto = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM episode WHERE animeId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM trackerLink WHERE animeId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM anime WHERE id = ?", arguments: [id])
        }
    }

    /// Refreshes the metadata of an existing row while keeping the user's library state.
    /// Inserts the anime when it is not stored yet.
    func upsertAnimeMetadata(_ anime: Anime) throws -> Anime {
        try dbQueue.write { db in
            guard let existing = try Anime.fetchOne(db, key: anime.id) else {
                try anime.save(db)
                return anime
            }
            var merged = anime
            merged.id = existing.id
            merged.sourceId = existing.sourceId
            merged.url = existing.url
            merged.inLibrary = existing.inLibrary
            merged.favorite = existing.favorite
            merged.pinned = existing.pinned
            merged.categoryId = existing.categoryId
            merged.mergedInto = existing.mergedInto
            merged.dateAdded = existing.dateAdded
            merged.customCoverURL = existing.customCoverURL
            merged.genres = anime.genres.isEmpty ? existing.genres : anime.genres
            merged.status = anime.status == .unknown ? existing.status : anime.status
            merged.lastFetched = Date()
            if merged.lastUpdated == nil { merged.lastUpdated = existing.lastUpdated }
            try merged.save(db)
            return merged
        }
    }

    // MARK: - Episodes

    func fetchEpisodes(animeId: String) throws -> [Episode] {
        try dbQueue.read { db in
            try Episode
                .filter(sql: "animeId = ?", arguments: [animeId])
                .order(Column("sortOrder"), Column("number"), Column("id"))
                .fetchAll(db)
        }
    }

    func fetchAllEpisodes() throws -> [Episode] {
        try dbQueue.read { db in
            try Episode.fetchAll(db)
        }
    }

    func fetchEpisode(id: String) throws -> Episode? {
        try dbQueue.read { db in
            try Episode.fetchOne(db, key: id)
        }
    }

    func saveEpisode(_ episode: Episode) throws {
        try dbQueue.write { db in
            try episode.save(db)
        }
    }

    func saveEpisodes(_ episodes: [Episode]) throws {
        guard !episodes.isEmpty else { return }
        try dbQueue.write { db in
            for episode in episodes {
                try episode.save(db)
            }
        }
    }

    func deleteEpisode(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM episode WHERE id = ?", arguments: [id])
        }
    }

    func deleteEpisodes(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try dbQueue.write { db in
            for id in ids {
                try db.execute(sql: "DELETE FROM episode WHERE id = ?", arguments: [id])
            }
        }
    }

    func deleteEpisodes(animeId: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM episode WHERE animeId = ?", arguments: [animeId])
        }
    }

    // MARK: - Categories

    func fetchCategories() throws -> [Category] {
        try dbQueue.read { db in
            try Category
                .order(Column("sortOrder"), Column("id"))
                .fetchAll(db)
        }
    }

    @discardableResult
    func saveCategory(_ category: Category) throws -> Category {
        try dbQueue.write { db in
            var value = category
            if value.id == nil {
                try value.insert(db)
            } else {
                try value.save(db)
            }
            return value
        }
    }

    func deleteCategory(id: Int64) throws {
        try dbQueue.write { db in
            try Category.deleteOne(db, key: id)
        }
    }

    // MARK: - Atomic batches

    /// Saves several anime rows in a single transaction.
    func saveAnimeBatch(_ anime: [Anime]) throws {
        guard !anime.isEmpty else { return }
        try dbQueue.write { db in
            for item in anime { try item.save(db) }
        }
    }

    /// Saves several category rows in a single transaction.
    func saveCategories(_ categories: [Category]) throws {
        guard !categories.isEmpty else { return }
        try dbQueue.write { db in
            for category in categories {
                var value = category
                try value.save(db)
            }
        }
    }

    /// Deletes a category, moves its anime to the fallback category and fixes the default flag atomically.
    func deleteCategory(id: Int64, reassignTo fallbackId: Int64?, markFallbackDefault: Bool) throws {
        try dbQueue.write { db in
            if let fallbackId {
                try db.execute(
                    sql: "UPDATE anime SET categoryId = ? WHERE categoryId = ?",
                    arguments: [fallbackId, id]
                )
            } else {
                try db.execute(sql: "UPDATE anime SET categoryId = NULL WHERE categoryId = ?", arguments: [id])
            }
            try Category.deleteOne(db, key: id)
            if markFallbackDefault, let fallbackId {
                try db.execute(sql: "UPDATE category SET isDefault = 1 WHERE id = ?", arguments: [fallbackId])
            }
        }
    }

    /// Every database change required by one mass-migration step, committed atomically.
    struct MigrationBatch: Sendable {
        var animeToSave: [Anime]
        var episodesToSave: [Episode]
        var episodeIdsToDelete: [String]
        var trackerLinkIdsToDelete: [String]
        var trackerLinksToSave: [TrackerLink]
    }

    func applyMigration(_ batch: MigrationBatch) throws {
        try dbQueue.write { db in
            for item in batch.animeToSave { try item.save(db) }
            for id in batch.episodeIdsToDelete {
                try db.execute(sql: "DELETE FROM episode WHERE id = ?", arguments: [id])
            }
            for episode in batch.episodesToSave { try episode.save(db) }
            for id in batch.trackerLinkIdsToDelete {
                try TrackerLink.deleteOne(db, key: id)
            }
            for link in batch.trackerLinksToSave { try link.save(db) }
        }
    }

    func defaultCategory() throws -> Category? {
        try dbQueue.read { db in
            let categories = try Category.order(Column("sortOrder"), Column("id")).fetchAll(db)
            return categories.first(where: { $0.isDefault }) ?? categories.first
        }
    }

    // MARK: - History

    func fetchHistory(limit: Int?) throws -> [HistoryEntry] {
        try dbQueue.read { db in
            var request = HistoryEntry.order(Column("watchedAt").desc, Column("id").desc)
            if let limit {
                request = request.limit(limit)
            }
            return try request.fetchAll(db)
        }
    }

    func addHistory(_ entry: HistoryEntry) throws {
        try upsertHistory(entry)
    }

    /// Inserts a history row, or refreshes the existing row for the same episode so each episode appears once.
    func upsertHistory(_ entry: HistoryEntry) throws {
        try dbQueue.write { db in
            if var existing = try HistoryEntry
                .filter(Column("episodeId") == entry.episodeId)
                .order(Column("watchedAt").desc, Column("id").desc)
                .fetchOne(db) {
                existing.animeId = entry.animeId
                existing.animeTitle = entry.animeTitle
                existing.episodeTitle = entry.episodeTitle
                existing.episodeNumber = entry.episodeNumber
                existing.sourceId = entry.sourceId
                existing.thumbnail = entry.thumbnail
                existing.watchedAt = entry.watchedAt
                existing.position = entry.position
                existing.duration = entry.duration
                try existing.update(db)
            } else {
                var value = entry
                try value.insert(db)
            }
        }
    }

    /// Updates the saved position of the most recent history row for an episode without creating a duplicate.
    func updateHistory(episodeId: String, position: Double, duration: Double, watchedAt: Date = Date()) throws {
        try dbQueue.write { db in
            guard var existing = try HistoryEntry
                .filter(Column("episodeId") == episodeId)
                .order(Column("watchedAt").desc, Column("id").desc)
                .fetchOne(db) else { return }
            existing.position = max(0, position)
            if duration > 0 {
                existing.duration = max(0, duration)
            }
            existing.watchedAt = watchedAt
            try existing.update(db)
        }
    }

    func deleteHistory(id: Int64) throws {
        try dbQueue.write { db in
            try HistoryEntry.deleteOne(db, key: id)
        }
    }

    func clearHistory() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM history")
        }
    }

    // MARK: - Extensions

    func fetchExtensions() throws -> [InstalledExtension] {
        try dbQueue.read { db in
            try InstalledExtension.order(Column("name")).fetchAll(db)
        }
    }

    func saveExtension(_ ext: InstalledExtension) throws {
        try dbQueue.write { db in
            try ext.save(db)
        }
    }

    func deleteExtension(id: String) throws {
        try dbQueue.write { db in
            try InstalledExtension.deleteOne(db, key: id)
            try db.execute(sql: "DELETE FROM extensionPreference WHERE extensionId = ?", arguments: [id])
        }
    }

    func extensionPreferences(extensionId: String) throws -> [String: JSONValue] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT \"key\", value FROM extensionPreference WHERE extensionId = ?",
                arguments: [extensionId]
            )
            var result: [String: JSONValue] = [:]
            for row in rows {
                let key: String = row["key"]
                let text: String? = row["value"]
                if let text, let value = JSONValue.decodeFromString(text) {
                    result[key] = value
                }
            }
            return result
        }
    }

    func setExtensionPreference(extensionId: String, key: String, value: JSONValue?) throws {
        try dbQueue.write { db in
            if let value, let text = JSONValue.encodeToString(value) {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO extensionPreference (extensionId, \"key\", value) VALUES (?, ?, ?)",
                    arguments: [extensionId, key, text]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM extensionPreference WHERE extensionId = ? AND \"key\" = ?",
                    arguments: [extensionId, key]
                )
            }
        }
    }

    func deleteExtensionPreferences(extensionId: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM extensionPreference WHERE extensionId = ?", arguments: [extensionId])
        }
    }

    // MARK: - Repositories

    func fetchRepositories() throws -> [RepositoryRecord] {
        try dbQueue.read { db in
            try RepositoryRecord.order(Column("addedAt")).fetchAll(db)
        }
    }

    func saveRepository(_ repo: RepositoryRecord) throws {
        try dbQueue.write { db in
            try repo.save(db)
        }
    }

    func deleteRepository(url: String) throws {
        try dbQueue.write { db in
            try RepositoryRecord.deleteOne(db, key: url)
            try db.execute(sql: "DELETE FROM repositoryIndex WHERE url = ?", arguments: [url])
        }
    }

    /// Caches the raw `index.min.json` payload of a repository for offline use.
    func saveRepositoryIndex(url: String, payload: String, fetchedAt: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO repositoryIndex (url, payload, fetchedAt) VALUES (?, ?, ?)",
                arguments: [url, payload, fetchedAt]
            )
        }
    }

    func fetchRepositoryIndex(url: String) throws -> (payload: String, fetchedAt: Date)? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT payload, fetchedAt FROM repositoryIndex WHERE url = ?",
                arguments: [url]
            ) else {
                return nil
            }
            let payload: String = row["payload"]
            let fetchedAt: Date = row["fetchedAt"]
            return (payload, fetchedAt)
        }
    }

    func deleteRepositoryIndex(url: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM repositoryIndex WHERE url = ?", arguments: [url])
        }
    }

    // MARK: - Saved searches

    func fetchSavedSearches() throws -> [SavedSearch] {
        try dbQueue.read { db in
            try SavedSearch.order(Column("createdAt").desc, Column("id").desc).fetchAll(db)
        }
    }

    @discardableResult
    func saveSavedSearch(_ search: SavedSearch) throws -> SavedSearch {
        try dbQueue.write { db in
            var value = search
            if value.id == nil {
                try value.insert(db)
            } else {
                try value.save(db)
            }
            return value
        }
    }

    func deleteSavedSearch(id: Int64) throws {
        try dbQueue.write { db in
            try SavedSearch.deleteOne(db, key: id)
        }
    }

    // MARK: - Tracker links

    func fetchTrackerLinks() throws -> [TrackerLink] {
        try dbQueue.read { db in
            try TrackerLink.fetchAll(db)
        }
    }

    func fetchTrackerLinks(animeId: String) throws -> [TrackerLink] {
        try dbQueue.read { db in
            try TrackerLink.filter(sql: "animeId = ?", arguments: [animeId]).fetchAll(db)
        }
    }

    func saveTrackerLink(_ link: TrackerLink) throws {
        try dbQueue.write { db in
            try link.save(db)
        }
    }

    func deleteTrackerLink(id: String) throws {
        try dbQueue.write { db in
            try TrackerLink.deleteOne(db, key: id)
        }
    }

    // MARK: - Downloads

    func fetchDownloads() throws -> [DownloadItem] {
        try dbQueue.read { db in
            try DownloadItem.order(Column("createdAt").desc).fetchAll(db)
        }
    }

    func fetchDownload(id: String) throws -> DownloadItem? {
        try dbQueue.read { db in
            try DownloadItem.fetchOne(db, key: id)
        }
    }

    func saveDownload(_ item: DownloadItem) throws {
        try dbQueue.write { db in
            try item.save(db)
        }
    }

    func deleteDownload(id: String) throws {
        try dbQueue.write { db in
            try DownloadItem.deleteOne(db, key: id)
        }
    }

    // MARK: - Backup and restore

    func snapshotForBackup() throws -> BackupPayload {
        try dbQueue.read { db in
            BackupPayload(
                anime: try Anime.fetchAll(db),
                episodes: try Episode.fetchAll(db),
                categories: try Category.order(Column("sortOrder"), Column("id")).fetchAll(db),
                history: try HistoryEntry.order(Column("watchedAt").desc, Column("id").desc).fetchAll(db),
                extensions: try InstalledExtension.fetchAll(db),
                repositories: try RepositoryRecord.fetchAll(db),
                savedSearches: try SavedSearch.order(Column("createdAt").desc).fetchAll(db),
                trackerLinks: try TrackerLink.fetchAll(db),
                downloads: try DownloadItem.fetchAll(db),
                settings: [:]
            )
        }
    }

    /// Restores a backup in a single transaction. When `replaceExisting` is true every table is wiped first.
    func restore(payload: BackupPayload, replaceExisting: Bool = true) throws -> BackupImportSummary {
        try dbQueue.write { db in
            if replaceExisting {
                for table in AppMigrations.tableNames {
                    try db.execute(sql: "DELETE FROM \(table)")
                }
            }

            var summary = BackupImportSummary()

            summary.categories = try saveAll(payload.categories, into: db)
            if payload.categories.isEmpty {
                var fallback = Category(name: "Par défaut", sortOrder: 0, isDefault: true)
                try fallback.insert(db)
            }
            let storedCategories = try Category.order(Column("sortOrder"), Column("id")).fetchAll(db)
            if let first = storedCategories.first, !storedCategories.contains(where: { $0.isDefault }) {
                var updated = first
                updated.isDefault = true
                try updated.save(db)
            }

            summary.anime = try saveAll(payload.anime, into: db)
            summary.episodes = try saveAll(payload.episodes, into: db)
            summary.extensions = try saveAll(payload.extensions, into: db)
            summary.repositories = try saveAll(payload.repositories, into: db)
            summary.savedSearches = try saveAll(payload.savedSearches, into: db)
            summary.history = try saveAll(payload.history, into: db)
            summary.trackerLinks = try saveAll(payload.trackerLinks, into: db)
            summary.downloads = try saveAll(payload.downloads, into: db)

            return summary
        }
    }

    // MARK: - Internal helpers

    private func saveAll<R: MutablePersistableRecord>(_ records: [R], into db: Database) throws -> Int {
        var saved = 0
        for record in records {
            var copy = record
            try copy.save(db)
            saved += 1
        }
        return saved
    }
}

