import Foundation
import GRDB

// GRDB record conformances for the shared model types. The models stay plain Codable structs
// so they can be used directly in backups, JSON payloads and SwiftUI views.

extension Anime: FetchableRecord, PersistableRecord {
    static let databaseTableName = "anime"
}

extension Episode: FetchableRecord, PersistableRecord {
    static let databaseTableName = "episode"
}

extension Category: FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "category"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension HistoryEntry: FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "history"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension InstalledExtension: FetchableRecord, PersistableRecord {
    static let databaseTableName = "extension"

    // Explicit row mapping: `sources` is a JSON array stored in a single TEXT column
    // and `kind` is a raw string, which the default Codable encoding cannot handle.
    init(row: Row) throws {
        id = row["id"]
        name = row["name"]
        version = row["version"]
        lang = row["lang"]
        nsfw = row["nsfw"]
        icon = row["icon"]
        summary = row["summary"]
        scriptURL = row["scriptURL"]
        repositoryURL = row["repositoryURL"]
        code = row["code"]
        installedAt = row["installedAt"]
        enabled = row["enabled"]
        sha256 = row["sha256"]
        let rawKind: String = row["kind"]
        kind = ExtensionKind(rawValue: rawKind) ?? .javascript
        packageName = row["packageName"]
        apkPath = row["apkPath"]
        versionCode = row["versionCode"]
        let rawSources: String = row["sources"]
        if let data = rawSources.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([RepositorySource].self, from: data) {
            sources = decoded
        } else {
            sources = []
        }
    }

    func encode(to container: inout PersistenceContainer) throws {
        container["id"] = id
        container["name"] = name
        container["version"] = version
        container["lang"] = lang
        container["nsfw"] = nsfw
        container["icon"] = icon
        container["summary"] = summary
        container["scriptURL"] = scriptURL
        container["repositoryURL"] = repositoryURL
        container["code"] = code
        container["installedAt"] = installedAt
        container["enabled"] = enabled
        container["sha256"] = sha256
        container["kind"] = kind.rawValue
        container["packageName"] = packageName
        container["apkPath"] = apkPath
        container["versionCode"] = versionCode
        let sourcesData = try JSONEncoder().encode(sources)
        container["sources"] = String(decoding: sourcesData, as: UTF8.self)
    }
}

extension RepositoryRecord: FetchableRecord, PersistableRecord {
    static let databaseTableName = "repository"
}

extension SavedSearch: FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "savedSearch"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension TrackerLink: FetchableRecord, PersistableRecord {
    static let databaseTableName = "trackerLink"
}

extension DownloadItem: FetchableRecord, PersistableRecord {
    static let databaseTableName = "download"
}
