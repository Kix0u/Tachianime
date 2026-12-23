import Foundation
import GRDB

enum AppMigrations {
    /// All tables used by Tachianime, in the order used to wipe the database.
    static let tableNames: [String] = [
        "repositoryIndex",
        "extensionPreference",
        "download",
        "trackerLink",
        "savedSearch",
        "history",
        "repository",
        "extension",
        "episode",
        "category",
        "anime"
    ]

    static func migrate(_ dbQueue: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial") { db in
            try createInitialSchema(db)
            try seedDefaultCategory(db)
        }
        migrator.registerMigration("v2_dalvik_extensions") { db in
            try db.alter(table: "extension") { t in
                t.add(column: "kind", .text).notNull().defaults(to: "javascript")
                t.add(column: "packageName", .text)
                t.add(column: "apkPath", .text)
                t.add(column: "versionCode", .integer)
                t.add(column: "sources", .text).notNull().defaults(to: "[]")
            }
            try db.create(table: "repositoryIndex") { t in
                t.primaryKey("url", .text).notNull()
                t.column("payload", .text).notNull()
                t.column("fetchedAt", .datetime).notNull()
            }
            try db.create(index: "extension_kind", on: "extension", columns: ["kind"])
        }
        migrator.registerMigration("v3_download_queue_order") { db in
            try db.alter(table: "download") { t in
                t.add(column: "queuePosition", .integer).notNull().defaults(to: 0)
            }
        }
        try migrator.migrate(dbQueue)
    }

    // MARK: - Schema

    private static func createInitialSchema(_ db: Database) throws {
        // Anime
        try db.create(table: "anime") { t in
            t.primaryKey("id", .text).notNull()
            t.column("sourceId", .text).notNull()
            t.column("url", .text).notNull()
            t.column("title", .text).notNull()
            t.column("thumbnail", .text)
            t.column("banner", .text)
            t.column("description", .text)
            t.column("genres", .text).notNull().defaults(to: "[]")
            t.column("status", .text).notNull()
            t.column("studio", .text)
            t.column("year", .integer)
            t.column("alternativeTitles", .text).notNull().defaults(to: "[]")
            t.column("inLibrary", .boolean).notNull().defaults(to: false)
            t.column("favorite", .boolean).notNull().defaults(to: false)
            t.column("pinned", .boolean).notNull().defaults(to: false)
            t.column("categoryId", .integer)
            t.column("mergedInto", .text)
            t.column("dateAdded", .datetime)
            t.column("lastUpdated", .datetime)
            t.column("lastFetched", .datetime)
            t.column("malId", .integer)
            t.column("anilistId", .integer)
            t.column("customCoverURL", .text)
        }

        // Episodes
        try db.create(table: "episode") { t in
            t.primaryKey("id", .text).notNull()
            t.column("animeId", .text).notNull()
            t.column("sourceId", .text).notNull()
            t.column("url", .text).notNull()
            t.column("number", .double).notNull().defaults(to: 0)
            t.column("title", .text)
            t.column("scanlator", .text)
            t.column("dateUpload", .datetime)
            t.column("thumbnail", .text)
            t.column("seen", .boolean).notNull().defaults(to: false)
            t.column("lastSeenAt", .datetime)
            t.column("bookmark", .boolean).notNull().defaults(to: false)
            t.column("filler", .boolean).notNull().defaults(to: false)
            t.column("downloaded", .boolean).notNull().defaults(to: false)
            t.column("lastPosition", .double).notNull().defaults(to: 0)
            t.column("duration", .double).notNull().defaults(to: 0)
            t.column("sortOrder", .integer).notNull().defaults(to: 0)
        }

        // Categories
        try db.create(table: "category") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("sortOrder", .integer).notNull().defaults(to: 0)
            t.column("isDefault", .boolean).notNull().defaults(to: false)
        }

        // History
        try db.create(table: "history") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("animeId", .text).notNull()
            t.column("episodeId", .text).notNull()
            t.column("animeTitle", .text).notNull()
            t.column("episodeTitle", .text).notNull()
            t.column("episodeNumber", .double).notNull().defaults(to: 0)
            t.column("sourceId", .text).notNull()
            t.column("thumbnail", .text)
            t.column("watchedAt", .datetime).notNull()
            t.column("position", .double).notNull().defaults(to: 0)
            t.column("duration", .double).notNull().defaults(to: 0)
        }

        // Installed extensions
        try db.create(table: "extension") { t in
            t.primaryKey("id", .text).notNull()
            t.column("name", .text).notNull()
            t.column("version", .text).notNull()
            t.column("lang", .text).notNull()
            t.column("nsfw", .boolean).notNull().defaults(to: false)
            t.column("icon", .text)
            t.column("summary", .text)
            t.column("scriptURL", .text)
            t.column("repositoryURL", .text)
            t.column("code", .text).notNull()
            t.column("installedAt", .datetime).notNull()
            t.column("enabled", .boolean).notNull().defaults(to: true)
            t.column("sha256", .text)
        }

        // Extension preferences
        try db.create(table: "extensionPreference") { t in
            t.column("extensionId", .text).notNull()
            t.column("key", .text).notNull()
            t.column("value", .text)
            t.primaryKey(["extensionId", "key"])
        }

        // Repositories
        try db.create(table: "repository") { t in
            t.primaryKey("url", .text).notNull()
            t.column("name", .text).notNull()
            t.column("isBundled", .boolean).notNull().defaults(to: false)
            t.column("addedAt", .datetime).notNull()
            t.column("lastRefreshedAt", .datetime)
            t.column("extensionCount", .integer).notNull().defaults(to: 0)
        }

        // Saved searches
        try db.create(table: "savedSearch") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("extensionId", .text).notNull()
            t.column("query", .text).notNull().defaults(to: "")
            t.column("filters", .text).notNull().defaults(to: "{}")
            t.column("createdAt", .datetime).notNull()
        }

        // Tracker links
        try db.create(table: "trackerLink") { t in
            t.primaryKey("id", .text).notNull()
            t.column("animeId", .text).notNull()
            t.column("tracker", .text).notNull()
            t.column("remoteId", .text).notNull()
            t.column("remoteTitle", .text)
            t.column("status", .text).notNull()
            t.column("score", .double).notNull().defaults(to: 0)
            t.column("progress", .integer).notNull().defaults(to: 0)
            t.column("totalEpisodes", .integer)
            t.column("startDate", .datetime)
            t.column("finishDate", .datetime)
            t.column("lastSyncedAt", .datetime)
            t.column("enabled", .boolean).notNull().defaults(to: true)
        }

        // Downloads
        try db.create(table: "download") { t in
            t.primaryKey("id", .text).notNull()
            t.column("animeId", .text).notNull()
            t.column("animeTitle", .text).notNull()
            t.column("episodeId", .text).notNull()
            t.column("episodeTitle", .text).notNull()
            t.column("episodeNumber", .double).notNull().defaults(to: 0)
            t.column("sourceId", .text).notNull()
            t.column("remoteURL", .text).notNull()
            t.column("localPath", .text)
            t.column("quality", .text).notNull().defaults(to: "Auto")
            t.column("server", .text)
            t.column("headers", .text).notNull().defaults(to: "{}")
            t.column("subtitles", .text).notNull().defaults(to: "[]")
            t.column("status", .text).notNull()
            t.column("progress", .double).notNull().defaults(to: 0)
            t.column("bytesReceived", .integer).notNull().defaults(to: 0)
            t.column("totalBytes", .integer).notNull().defaults(to: 0)
            t.column("errorMessage", .text)
            t.column("createdAt", .datetime).notNull()
            t.column("completedAt", .datetime)
            t.column("watched", .boolean).notNull().defaults(to: false)
        }

        // Indexes
        try db.create(index: "anime_library", on: "anime", columns: ["inLibrary", "mergedInto"])
        try db.create(index: "anime_source", on: "anime", columns: ["sourceId"])
        try db.create(index: "anime_mergedInto", on: "anime", columns: ["mergedInto"])
        try db.create(index: "episode_animeId", on: "episode", columns: ["animeId"])
        try db.create(index: "history_watchedAt", on: "history", columns: ["watchedAt"])
        try db.create(index: "trackerLink_animeId", on: "trackerLink", columns: ["animeId"])
        try db.create(index: "download_status", on: "download", columns: ["status"])
        try db.create(index: "savedSearch_createdAt", on: "savedSearch", columns: ["createdAt"])
    }

    private static func seedDefaultCategory(_ db: Database) throws {
        let count = try Category.fetchCount(db)
        guard count == 0 else { return }
        var category = Category(name: "Par défaut", sortOrder: 0, isDefault: true)
        try category.insert(db)
    }
}
