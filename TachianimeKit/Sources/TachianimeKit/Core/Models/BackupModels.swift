import Foundation

// MARK: - Sections

/// Granular sections selectable when exporting or restoring a backup.
struct BackupSections: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    static let libraryEntries = BackupSections(rawValue: 1 << 0)
    static let categories = BackupSections(rawValue: 1 << 1)
    static let episodesProgress = BackupSections(rawValue: 1 << 2)
    static let history = BackupSections(rawValue: 1 << 3)
    static let trackers = BackupSections(rawValue: 1 << 4)
    static let settings = BackupSections(rawValue: 1 << 5)
    static let extensionRepositories = BackupSections(rawValue: 1 << 6)
    static let extensionPreferences = BackupSections(rawValue: 1 << 7)

    static let all: BackupSections = [
        .libraryEntries, .categories, .episodesProgress, .history, .trackers,
        .settings, .extensionRepositories, .extensionPreferences
    ]

    static let ordered: [BackupSections] = [
        .libraryEntries, .categories, .episodesProgress, .history, .trackers,
        .settings, .extensionRepositories, .extensionPreferences
    ]

    var title: String {
        switch self {
        case .libraryEntries: return "Entrées de bibliothèque"
        case .categories: return "Catégories"
        case .episodesProgress: return "Épisodes et progression"
        case .history: return "Historique"
        case .trackers: return "Suivi des trackers"
        case .settings: return "Paramètres de l'application"
        case .extensionRepositories: return "Dépôts et extensions"
        case .extensionPreferences: return "Préférences d'extensions"
        default: return "Section"
        }
    }

    var subtitle: String {
        switch self {
        case .libraryEntries: return "Animés de la bibliothèque, favoris et métadonnées"
        case .categories: return "Catégories, ordre et catégorie par défaut"
        case .episodesProgress: return "Liste des épisodes, épisodes vus et positions de lecture"
        case .history: return "Entrées de l'historique chronologique"
        case .trackers: return "Correspondances et progression des trackers (sans jetons)"
        case .settings: return "Préférences d'apparence, de lecture et de téléchargement"
        case .extensionRepositories: return "Extensions installées (paquets APK) et dépôts index.min.json"
        case .extensionPreferences: return "Valeurs des préférences propres à chaque extension"
        default: return ""
        }
    }

    var systemImage: String {
        switch self {
        case .libraryEntries: return "books.vertical.fill"
        case .categories: return "folder.fill"
        case .episodesProgress: return "play.rectangle.fill"
        case .history: return "clock.arrow.circlepath"
        case .trackers: return "chart.line.uptrend.xyaxis"
        case .settings: return "gearshape.fill"
        case .extensionRepositories: return "puzzlepiece.extension.fill"
        case .extensionPreferences: return "slider.horizontal.3"
        default: return "square.stack.3d.up.fill"
        }
    }

    /// Returns the subset of selections enabled by a dictionary of switches.
    static func from(enabled: [BackupSections: Bool]) -> BackupSections {
        var result: BackupSections = []
        for section in ordered where enabled[section] == true {
            result.insert(section)
        }
        return result
    }
}

// MARK: - Restore mode

enum BackupRestoreMode: String, CaseIterable, Identifiable, Sendable {
    case replace
    case merge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .replace: return "Remplacer"
        case .merge: return "Fusionner"
        }
    }

    var explanation: String {
        switch self {
        case .replace: return "Les sections restaurées remplacent les données actuelles de l'application."
        case .merge: return "Les données actuelles sont conservées ; les doublons sont fusionnés."
        }
    }
}

// MARK: - Payload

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
    /// Per-extension preferences keyed by extension identifier.
    var extensionPreferences: [String: [String: JSONValue]]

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
        settings: [String: JSONValue] = [:],
        extensionPreferences: [String: [String: JSONValue]] = [:]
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
        self.extensionPreferences = extensionPreferences
    }

    static let currentFormatVersion = 2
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
        extensionPreferences = (try? container.decodeIfPresent([String: [String: JSONValue]].self, forKey: .extensionPreferences)) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, createdAt, appVersion, anime, episodes, categories, history
        case extensions, repositories, savedSearches, trackerLinks, downloads, settings
        case extensionPreferences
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
    var extensionPreferences: Int = 0
    var duplicatesMerged: Int = 0
    var errors: [String] = []
    var format: String? = nil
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

    var isProtobuf: Bool {
        name.lowercased().hasSuffix(".tachibk")
    }
}

enum BackupError: LocalizedError, Sendable {
    case unreadableFile
    case unsupportedFormat(Int)
    case invalidArchive
    case iCloudUnavailable
    case writeFailed(String)
    case archiveFailure(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Impossible de lire le fichier de sauvegarde."
        case let .unsupportedFormat(version): return "Format de sauvegarde non pris en charge (version \(version))."
        case .invalidArchive: return "Archive de sauvegarde invalide ou corrompue."
        case .iCloudUnavailable: return "iCloud Drive n'est pas disponible sur cet appareil."
        case let .writeFailed(reason): return "Écriture impossible : \(reason)"
        case let .archiveFailure(reason): return "Archive illisible : \(reason)"
        }
    }
}
