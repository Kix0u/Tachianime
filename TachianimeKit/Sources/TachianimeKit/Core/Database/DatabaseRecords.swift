import Foundation
import GRDB

// GRDB record types for the normalized library schema managed by `DatabaseManager`.
// Timestamps are stored as epoch milliseconds (`Int64`) and booleans as SQLite 0/1.

// MARK: - animes

struct AnimeRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "animes"

    var id: Int64?
    var sourceId: String
    var url: String
    var title: String
    var artist: String?
    var author: String?
    var description: String?
    var genre: String?
    var status: Int
    var thumbnailUrl: String?
    var favorite: Bool
    var lastUpdate: Int64?
    var nextUpdate: Int64?
    var initialized: Bool
    var viewerFlags: Int
    var episodeFlags: Int
    var coverLastModified: Int64
    var dateAdded: Int64
    var updateStrategy: Int
    var calculateInterval: Int

    init(
        id: Int64? = nil,
        sourceId: String,
        url: String,
        title: String,
        artist: String? = nil,
        author: String? = nil,
        description: String? = nil,
        genre: String? = nil,
        status: Int = 0,
        thumbnailUrl: String? = nil,
        favorite: Bool = false,
        lastUpdate: Int64? = nil,
        nextUpdate: Int64? = nil,
        initialized: Bool = true,
        viewerFlags: Int = 0,
        episodeFlags: Int = 0,
        coverLastModified: Int64 = 0,
        dateAdded: Int64 = 0,
        updateStrategy: Int = 0,
        calculateInterval: Int = 0
    ) {
        self.id = id
        self.sourceId = sourceId
        self.url = url
        self.title = title
        self.artist = artist
        self.author = author
        self.description = description
        self.genre = genre
        self.status = status
        self.thumbnailUrl = thumbnailUrl
        self.favorite = favorite
        self.lastUpdate = lastUpdate
        self.nextUpdate = nextUpdate
        self.initialized = initialized
        self.viewerFlags = viewerFlags
        self.episodeFlags = episodeFlags
        self.coverLastModified = coverLastModified
        self.dateAdded = dateAdded
        self.updateStrategy = updateStrategy
        self.calculateInterval = calculateInterval
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - episodes

struct EpisodeRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "episodes"

    var id: Int64?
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
    var lastModifiedAt: Int64
    var downloaded: Bool

    init(
        id: Int64? = nil,
        animeId: Int64,
        url: String,
        name: String,
        scanlator: String? = nil,
        seen: Bool = false,
        bookmark: Bool = false,
        lastSecondSeen: Int64 = 0,
        totalSeconds: Int64 = 0,
        episodeNumber: Double = 0,
        sourceOrder: Int = 0,
        dateFetch: Int64 = 0,
        dateUpload: Int64 = 0,
        lastModifiedAt: Int64 = 0,
        downloaded: Bool = false
    ) {
        self.id = id
        self.animeId = animeId
        self.url = url
        self.name = name
        self.scanlator = scanlator
        self.seen = seen
        self.bookmark = bookmark
        self.lastSecondSeen = lastSecondSeen
        self.totalSeconds = totalSeconds
        self.episodeNumber = episodeNumber
        self.sourceOrder = sourceOrder
        self.dateFetch = dateFetch
        self.dateUpload = dateUpload
        self.lastModifiedAt = lastModifiedAt
        self.downloaded = downloaded
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - categories

struct CategoryRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    static let databaseTableName = "categories"

    var id: Int64
    var name: String
    var sort: Int
    var flags: Int
    var hidden: Bool

    init(id: Int64, name: String, sort: Int = 0, flags: Int = 0, hidden: Bool = false) {
        self.id = id
        self.name = name
        self.sort = sort
        self.flags = flags
        self.hidden = hidden
    }
}

// MARK: - animes_categories

struct AnimeCategoryRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "animes_categories"

    var id: Int64?
    var animeId: Int64
    var categoryId: Int64

    init(id: Int64? = nil, animeId: Int64, categoryId: Int64) {
        self.id = id
        self.animeId = animeId
        self.categoryId = categoryId
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - history

struct HistoryRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "library_history"

    var id: Int64?
    var episodeId: Int64
    var lastSeen: Int64?
    var timeSeen: Int64

    init(id: Int64? = nil, episodeId: Int64, lastSeen: Int64? = nil, timeSeen: Int64 = 0) {
        self.id = id
        self.episodeId = episodeId
        self.lastSeen = lastSeen
        self.timeSeen = timeSeen
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - tracks

struct TrackRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "tracks"

    var id: Int64?
    var animeId: Int64
    var trackerId: String
    var remoteId: String?
    var libraryId: String?
    var title: String?
    var lastEpisodeSeen: Int
    var totalEpisodes: Int?
    var status: Int
    var score: Double
    var remoteUrl: String?
    var startDate: Int64?
    var finishDate: Int64?

    init(
        id: Int64? = nil,
        animeId: Int64,
        trackerId: String,
        remoteId: String? = nil,
        libraryId: String? = nil,
        title: String? = nil,
        lastEpisodeSeen: Int = 0,
        totalEpisodes: Int? = nil,
        status: Int = 0,
        score: Double = 0,
        remoteUrl: String? = nil,
        startDate: Int64? = nil,
        finishDate: Int64? = nil
    ) {
        self.id = id
        self.animeId = animeId
        self.trackerId = trackerId
        self.remoteId = remoteId
        self.libraryId = libraryId
        self.title = title
        self.lastEpisodeSeen = lastEpisodeSeen
        self.totalEpisodes = totalEpisodes
        self.status = status
        self.score = score
        self.remoteUrl = remoteUrl
        self.startDate = startDate
        self.finishDate = finishDate
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - extension_repos

struct ExtensionRepoRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    static let databaseTableName = "extension_repos"

    var baseUrl: String
    var name: String
    var shortName: String?
    var website: String?
    var signingKeyFingerprint: String?

    init(
        baseUrl: String,
        name: String,
        shortName: String? = nil,
        website: String? = nil,
        signingKeyFingerprint: String? = nil
    ) {
        self.baseUrl = baseUrl
        self.name = name
        self.shortName = shortName
        self.website = website
        self.signingKeyFingerprint = signingKeyFingerprint
    }
}

// MARK: - installed_extensions

struct InstalledExtensionRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    static let databaseTableName = "installed_extensions"

    var pkgName: String
    var name: String
    var versionName: String
    var versionCode: Int64
    var lang: String
    var isNsfw: Bool
    var apkPath: String?
    var iconPath: String?
    var isEnabled: Bool

    init(
        pkgName: String,
        name: String,
        versionName: String,
        versionCode: Int64 = 0,
        lang: String,
        isNsfw: Bool = false,
        apkPath: String? = nil,
        iconPath: String? = nil,
        isEnabled: Bool = true
    ) {
        self.pkgName = pkgName
        self.name = name
        self.versionName = versionName
        self.versionCode = versionCode
        self.lang = lang
        self.isNsfw = isNsfw
        self.apkPath = apkPath
        self.iconPath = iconPath
        self.isEnabled = isEnabled
    }
}

// MARK: - merged_animes

struct MergedAnimeRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "merged_animes"

    var id: Int64?
    var mergeId: Int64
    var animeId: Int64?
    var animeUrl: String
    var animeSourceId: String
    var isInfoSource: Bool
    var getEpisodeUpdates: Bool
    var downloadChapters: Bool
    var priority: Int

    init(
        id: Int64? = nil,
        mergeId: Int64,
        animeId: Int64? = nil,
        animeUrl: String,
        animeSourceId: String,
        isInfoSource: Bool = false,
        getEpisodeUpdates: Bool = true,
        downloadChapters: Bool = false,
        priority: Int = 0
    ) {
        self.id = id
        self.mergeId = mergeId
        self.animeId = animeId
        self.animeUrl = animeUrl
        self.animeSourceId = animeSourceId
        self.isInfoSource = isInfoSource
        self.getEpisodeUpdates = getEpisodeUpdates
        self.downloadChapters = downloadChapters
        self.priority = priority
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - saved_searches

struct SavedSearchRecord: Codable, FetchableRecord, MutablePersistableRecord, Hashable, Sendable {
    static let databaseTableName = "saved_searches"

    var id: Int64?
    var sourceId: String
    var name: String
    var query: String
    var filtersJson: String

    init(
        id: Int64? = nil,
        sourceId: String,
        name: String,
        query: String = "",
        filtersJson: String = "{}"
    ) {
        self.id = id
        self.sourceId = sourceId
        self.name = name
        self.query = query
        self.filtersJson = filtersJson
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
