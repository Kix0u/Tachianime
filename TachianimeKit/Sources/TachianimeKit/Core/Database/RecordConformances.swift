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
