import Foundation

struct BackupPayload: Codable, Sendable {
    var formatVersion: Int
    var createdAt: Date
    var appVersion: String
    var anime: [Anime]
    var episodes: [Episode]
    var categories: [Category]
    var history: [HistoryEntry]
    var extensions: [InstalledExtension]
    var repositories: [RepositoryRecord]
    var savedSearches: [SavedSearch]
    var trackerLinks: [TrackerLink]
    var downloads: [DownloadItem]
    var settings: [String: JSONValue]

    init(
        formatVersion: Int = BackupPayload.currentFormatVersion,
        createdAt: Date = Date(),
        appVersion: String = BackupPayload.appVersion,
        anime: [Anime] = [],
        episodes: [Episode] = [],
        categories: [Category] = [],
        history: [HistoryEntry] = [],
        extensions: [InstalledExtension] = [],
        repositories: [RepositoryRecord] = [],
        savedSearches: [SavedSearch] = [],
        trackerLinks: [TrackerLink] = [],
        downloads: [DownloadItem] = [],
        settings: [String: JSONValue] = [:]
    ) {
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.anime = anime
        self.episodes = episodes
        self.categories = categories
        self.history = history
        self.extensions = extensions
        self.repositories = repositories
        self.savedSearches = savedSearches
        self.trackerLinks = trackerLinks
        self.downloads = downloads
        self.settings = settings
    }

    static let currentFormatVersion = 1
    static let appVersion = "1.0.0"

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = container.flexibleInt(.formatVersion) ?? 1
        createdAt = container.flexibleDate(.createdAt) ?? Date()
        appVersion = container.flexibleString(.appVersion) ?? BackupPayload.appVersion
        anime = (try? container.decodeIfPresent([Anime].self, forKey: .anime)) ?? []
        episodes = (try? container.decodeIfPresent([Episode].self, forKey: .episodes)) ?? []
        categories = (try? container.decodeIfPresent([Category].self, forKey: .categories)) ?? []
        history = (try? container.decodeIfPresent([HistoryEntry].self, forKey: .history)) ?? []
        extensions = (try? container.decodeIfPresent([InstalledExtension].self, forKey: .extensions)) ?? []
        repositories = (try? container.decodeIfPresent([RepositoryRecord].self, forKey: .repositories)) ?? []
        savedSearches = (try? container.decodeIfPresent([SavedSearch].self, forKey: .savedSearches)) ?? []
        trackerLinks = (try? container.decodeIfPresent([TrackerLink].self, forKey: .trackerLinks)) ?? []
        downloads = (try? container.decodeIfPresent([DownloadItem].self, forKey: .downloads)) ?? []
        settings = (try? container.decodeIfPresent([String: JSONValue].self, forKey: .settings)) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, createdAt, appVersion, anime, episodes, categories, history
        case extensions, repositories, savedSearches, trackerLinks, downloads, settings
    }
}

struct BackupImportSummary: Sendable {
    var anime: Int = 0
    var episodes: Int = 0
    var categories: Int = 0
    var history: Int = 0
    var extensions: Int = 0
    var skippedExtensions: Int = 0
    var repositories: Int = 0
    var savedSearches: Int = 0
    var trackerLinks: Int = 0
    var downloads: Int = 0
    var settings: Int = 0
}

struct BackupFile: Identifiable, Hashable, Sendable {
    var url: URL
    var name: String
    var createdAt: Date?
    var sizeBytes: Int64?
    var isICloud: Bool

    var id: String { url.path }

    init(url: URL, name: String? = nil, createdAt: Date? = nil, sizeBytes: Int64? = nil, isICloud: Bool = false) {
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.createdAt = createdAt
        self.sizeBytes = sizeBytes
        self.isICloud = isICloud
    }
}

enum BackupError: LocalizedError, Sendable {
    case unreadableFile
    case unsupportedFormat(Int)
    case invalidArchive
    case iCloudUnavailable
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Impossible de lire le fichier de sauvegarde."
        case let .unsupportedFormat(version): return "Format de sauvegarde non pris en charge (version \(version))."
        case .invalidArchive: return "Archive de sauvegarde invalide."
        case .iCloudUnavailable: return "iCloud Drive n'est pas disponible sur cet appareil."
        case let .writeFailed(reason): return "Écriture impossible : \(reason)"
        }
    }
}
