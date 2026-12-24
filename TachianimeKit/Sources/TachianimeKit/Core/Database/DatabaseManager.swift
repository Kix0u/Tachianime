import Foundation
import GRDB

/// Owns the normalized library schema (GRDB / SQLite) used by the reactive repositories
/// and by the Library and Updates screens.
///
/// `DatabaseManager` shares the `DatabaseQueue` of `AppDatabase` so every table lives in the
/// same SQLite file. Its migrations use identifiers that are unique in the shared
/// `grdb_migrations` table, so they run after the legacy `AppDatabase` migrations without
/// interfering with them.
final class DatabaseManager: @unchecked Sendable {
    let dbQueue: DatabaseQueue

    static let defaultCategoryName = "Par défaut"
    static let defaultCategoryId: Int64 = 1

    // MARK: - Lifecycle

    init(database: AppDatabase) {
        self.dbQueue = database.dbQueue
        do {
            try Self.makeMigrator().migrate(dbQueue)
        } catch {
            print("[Tachianime] Library schema migration failed: \(error)")
        }
    }

    // MARK: - Migrations

    private static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("library_v1_schema") { db in
            try createSchema(db)
        }
        migrator.registerMigration("library_v2_indexes") { db in
            try createIndexes(db)
        }
        migrator.registerMigration("library_v3_seed") { db in
            try seedDefaultCategory(db)
        }
        return migrator
    }

    // MARK: - Schema

    private static func createSchema(_ db: Database) throws {
        // Anime catalog rows. `favorite` marks library membership (1 = in library).
        try db.create(table: "animes") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("sourceId", .text).notNull()
            t.column("url", .text).notNull()
            t.column("title", .text).notNull()
            t.column("artist", .text)
            t.column("author", .text)
            t.column("description", .text)
            t.column("genre", .text)
            t.column("status", .integer).notNull().defaults(to: 0)
            t.column("thumbnailUrl", .text)
            t.column("favorite", .boolean).notNull().defaults(to: false)
            t.column("lastUpdate", .integer)
            t.column("nextUpdate", .integer)
            t.column("initialized", .boolean).notNull().defaults(to: true)
            t.column("viewerFlags", .integer).notNull().defaults(to: 0)
            t.column("episodeFlags", .integer).notNull().defaults(to: 0)
            t.column("coverLastModified", .integer).notNull().defaults(to: 0)
            t.column("dateAdded", .integer).notNull().defaults(to: 0)
            t.column("updateStrategy", .integer).notNull().defaults(to: 0)
            t.column("calculateInterval", .integer).notNull().defaults(to: 0)
        }

        // Episodes of an anime. Dates are epoch milliseconds; 0 means "unknown".
        // `downloaded` is a projection flag used by the library counters, filters and Updates tab.
        try db.create(table: "episodes") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("animeId", .integer).notNull().references("animes", onDelete: .cascade)
            t.column("url", .text).notNull()
            t.column("name", .text).notNull()
            t.column("scanlator", .text)
            t.column("seen", .boolean).notNull().defaults(to: false)
            t.column("bookmark", .boolean).notNull().defaults(to: false)
            t.column("lastSecondSeen", .integer).notNull().defaults(to: 0)
            t.column("totalSeconds", .integer).notNull().defaults(to: 0)
            t.column("episodeNumber", .double).notNull().defaults(to: 0)
            t.column("sourceOrder", .integer).notNull().defaults(to: 0)
            t.column("dateFetch", .integer).notNull().defaults(to: 0)
            t.column("dateUpload", .integer).notNull().defaults(to: 0)
            t.column("lastModifiedAt", .integer).notNull().defaults(to: 0)
            t.column("downloaded", .boolean).notNull().defaults(to: false)
        }

        // Library categories. Ids are preserved from the legacy `category` table.
        // `flags` bit 0 marks the default category.
        try db.create(table: "categories") { t in
            t.column("id", .integer).notNull().primaryKey()
            t.column("name", .text).notNull()
            t.column("sort", .integer).notNull().defaults(to: 0)
            t.column("flags", .integer).notNull().defaults(to: 0)
            t.column("hidden", .boolean).notNull().defaults(to: false)
        }

        // Many-to-many association between animes and categories.
        try db.create(table: "animes_categories") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("animeId", .integer).notNull().references("animes", onDelete: .cascade)
            t.column("categoryId", .integer).notNull().references("categories", onDelete: .cascade)
        }

        // Watch history mirror, one row per episode. The table is named `library_history`
        // because the canonical watch history owned by `AppDatabase` already uses `history`
        // in the same SQLite file.
        try db.create(table: "library_history") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("episodeId", .integer).notNull().unique().references("episodes", onDelete: .cascade)
            t.column("lastSeen", .integer)
            t.column("timeSeen", .integer).notNull().defaults(to: 0)
        }

        // Tracker links (AniList, MyAnimeList, Kitsu, Simkl, Shikimori).
        try db.create(table: "tracks") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("animeId", .integer).notNull().references("animes", onDelete: .cascade)
            t.column("trackerId", .text).notNull()
            t.column("remoteId", .text)
            t.column("libraryId", .text)
            t.column("title", .text)
            t.column("lastEpisodeSeen", .integer).notNull().defaults(to: 0)
            t.column("totalEpisodes", .integer)
            t.column("status", .integer).notNull().defaults(to: 0)
            t.column("score", .double).notNull().defaults(to: 0)
            t.column("remoteUrl", .text)
            t.column("startDate", .integer)
            t.column("finishDate", .integer)
        }

        // Extension repositories and installed extensions.
        try db.create(table: "extension_repos") { t in
            t.primaryKey("baseUrl", .text).notNull()
            t.column("name", .text).notNull()
            t.column("shortName", .text)
            t.column("website", .text)
            t.column("signingKeyFingerprint", .text)
        }

        try db.create(table: "installed_extensions") { t in
            t.primaryKey("pkgName", .text).notNull()
            t.column("name", .text).notNull()
            t.column("versionName", .text).notNull()
            t.column("versionCode", .integer).notNull().defaults(to: 0)
            t.column("lang", .text).notNull()
            t.column("isNsfw", .boolean).notNull().defaults(to: false)
            t.column("apkPath", .text)
            t.column("iconPath", .text)
            t.column("isEnabled", .boolean).notNull().defaults(to: true)
        }

        // Merged anime entries. `mergeId` is the primary entry, `animeId` a secondary entry.
        try db.create(table: "merged_animes") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("mergeId", .integer).notNull().references("animes", onDelete: .cascade)
            t.column("animeId", .integer).references("animes", onDelete: .setNull)
            t.column("animeUrl", .text).notNull()
            t.column("animeSourceId", .text).notNull()
            t.column("isInfoSource", .boolean).notNull().defaults(to: false)
            t.column("getEpisodeUpdates", .boolean).notNull().defaults(to: true)
            t.column("downloadChapters", .boolean).notNull().defaults(to: false)
            t.column("priority", .integer).notNull().defaults(to: 0)
        }

        // Saved searches (source id, query and JSON-encoded filters).
        try db.create(table: "saved_searches") { t in
            t.column("id", .integer).notNull().primaryKey()
            t.column("sourceId", .text).notNull()
            t.column("name", .text).notNull()
            t.column("query", .text).notNull().defaults(to: "")
            t.column("filtersJson", .text).notNull().defaults(to: "{}")
        }
    }

    // MARK: - Indexes

    private static func createIndexes(_ db: Database) throws {
        // Unique indexes required by the upserts (ON CONFLICT targets).
        try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS animes_source_url ON animes(sourceId, url)")
        try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS episodes_anime_url ON episodes(animeId, url)")
        try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS animes_categories_unique ON animes_categories(animeId, categoryId)")

        // Lookup indexes.
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS animes_favorite ON animes(favorite)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS episodes_anime ON episodes(animeId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS episodes_unseen ON episodes(animeId, seen)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS animes_categories_anime ON animes_categories(animeId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS animes_categories_category ON animes_categories(categoryId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS library_history_lastSeen ON library_history(lastSeen)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS tracks_anime ON tracks(animeId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS tracks_tracker ON tracks(trackerId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS merged_animes_merge ON merged_animes(mergeId)")
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS installed_extensions_enabled ON installed_extensions(isEnabled)")
    }

    // MARK: - Seed

    private static func seedDefaultCategory(_ db: Database) throws {
        try db.execute(
            sql: """
            INSERT OR IGNORE INTO categories (id, name, sort, flags, hidden)
            SELECT ?, ?, 0, 1, 0
            WHERE NOT EXISTS (SELECT 1 FROM categories)
            """,
            arguments: [defaultCategoryId, defaultCategoryName]
        )
    }
}
