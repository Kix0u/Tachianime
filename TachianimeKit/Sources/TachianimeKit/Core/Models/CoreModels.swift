import Foundation

// MARK: - Anime status

enum AnimeStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case ongoing
    case completed
    case hiatus
    case cancelled
    case unknown

    var displayName: String {
        switch self {
        case .ongoing: return "En cours"
        case .completed: return "Terminé"
        case .hiatus: return "En pause"
        case .cancelled: return "Annulé"
        case .unknown: return "Inconnu"
        }
    }

    var systemImage: String {
        switch self {
        case .ongoing: return "play.circle.fill"
        case .completed: return "checkmark.seal.fill"
        case .hiatus: return "pause.circle.fill"
        case .cancelled: return "xmark.seal.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    static func parse(_ raw: String?) -> AnimeStatus {
        guard let raw else { return .unknown }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.isEmpty { return .unknown }
        if value.contains("ongoing") || value.contains("releasing") || value.contains("airing") || value.contains("en cours") || value.contains("cour") {
            if value.contains("finished") || value.contains("complete") { return .completed }
            if value.contains("not yet") || value.contains("upcoming") { return .unknown }
            return .ongoing
        }
        if value.contains("complete") || value.contains("finished") || value.contains("termin") { return .completed }
        if value.contains("hiatus") || value.contains("pause") { return .hiatus }
        if value.contains("cancel") || value.contains("annul") { return .cancelled }
        return .unknown
    }
}

// MARK: - Anime

struct Anime: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var sourceId: String
    var url: String
    var title: String
    var thumbnail: String?
    var banner: String?
    var description: String?
    var genres: [String]
    var status: AnimeStatus
    var studio: String?
    var year: Int?
    var alternativeTitles: [String]

    // Library state
    var inLibrary: Bool
    var favorite: Bool
    var pinned: Bool
    var categoryId: Int64?
    var mergedInto: String?
    var dateAdded: Date?
    var lastUpdated: Date?
    var lastFetched: Date?

    // Tracker identifiers discovered from source metadata
    var malId: Int?
    var anilistId: Int?

    // Optional user provided cover
    var customCoverURL: String?

    init(
        id: String? = nil,
        sourceId: String,
        url: String,
        title: String,
        thumbnail: String? = nil,
        banner: String? = nil,
        description: String? = nil,
        genres: [String] = [],
        status: AnimeStatus = .unknown,
        studio: String? = nil,
        year: Int? = nil,
        alternativeTitles: [String] = [],
        inLibrary: Bool = false,
        favorite: Bool = false,
        pinned: Bool = false,
        categoryId: Int64? = nil,
        mergedInto: String? = nil,
        dateAdded: Date? = nil,
        lastUpdated: Date? = nil,
        lastFetched: Date? = nil,
        malId: Int? = nil,
        anilistId: Int? = nil,
        customCoverURL: String? = nil
    ) {
        self.id = id ?? Anime.makeID(sourceId: sourceId, url: url)
        self.sourceId = sourceId
        self.url = url
        self.title = title
        self.thumbnail = thumbnail
        self.banner = banner
        self.description = description
        self.genres = genres
        self.status = status
        self.studio = studio
        self.year = year
        self.alternativeTitles = alternativeTitles
        self.inLibrary = inLibrary
        self.favorite = favorite
        self.pinned = pinned
        self.categoryId = categoryId
        self.mergedInto = mergedInto
        self.dateAdded = dateAdded
        self.lastUpdated = lastUpdated
        self.lastFetched = lastFetched
        self.malId = malId
        self.anilistId = anilistId
        self.customCoverURL = customCoverURL
    }

    static func makeID(sourceId: String, url: String) -> String {
        "\(sourceId)|\(url)"
    }

    var coverURL: URL? {
        let raw = customCoverURL ?? thumbnail ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        return URL(string: trimmed)
    }

    var bannerURL: URL? {
        let raw = banner ?? thumbnail ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        return URL(string: trimmed)
    }

    var isMergedSecondary: Bool { mergedInto != nil }
}

// MARK: - Episode

struct Episode: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var animeId: String
    var sourceId: String
    var url: String
    var number: Double
    var title: String?
    var scanlator: String?
    var dateUpload: Date?
    var thumbnail: String?
    var seen: Bool
    var lastSeenAt: Date?
    var bookmark: Bool
    var filler: Bool
    var downloaded: Bool
    var lastPosition: Double
    var duration: Double
    var sortOrder: Int

    init(
        id: String? = nil,
        animeId: String,
        sourceId: String,
        url: String,
        number: Double,
        title: String? = nil,
        scanlator: String? = nil,
        dateUpload: Date? = nil,
        thumbnail: String? = nil,
        seen: Bool = false,
        lastSeenAt: Date? = nil,
        bookmark: Bool = false,
        filler: Bool = false,
        downloaded: Bool = false,
        lastPosition: Double = 0,
        duration: Double = 0,
        sortOrder: Int = 0
    ) {
        self.id = id ?? Episode.makeID(animeId: animeId, url: url)
        self.animeId = animeId
        self.sourceId = sourceId
        self.url = url
        self.number = number
        self.title = title
        self.scanlator = scanlator
        self.dateUpload = dateUpload
        self.thumbnail = thumbnail
        self.seen = seen
        self.lastSeenAt = lastSeenAt
        self.bookmark = bookmark
        self.filler = filler
        self.downloaded = downloaded
        self.lastPosition = lastPosition
        self.duration = duration
        self.sortOrder = sortOrder
    }

    static func makeID(animeId: String, url: String) -> String {
        "\(animeId)|\(url)"
    }

    var displayNumber: String {
        if number.rounded() == number {
            return String(Int(number))
        }
        return String(format: "%.1f", number)
    }

    var episodeLabel: String {
        "Épisode \(displayNumber)"
    }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(lastPosition / duration, 0), 1)
    }
}

// MARK: - Category

struct Category: Identifiable, Codable, Hashable, Sendable {
    var id: Int64?
    var name: String
    var sortOrder: Int
    var isDefault: Bool

    init(id: Int64? = nil, name: String, sortOrder: Int = 0, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.isDefault = isDefault
    }
}

// MARK: - History

struct HistoryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: Int64?
    var animeId: String
    var episodeId: String
    var animeTitle: String
    var episodeTitle: String
    var episodeNumber: Double
    var sourceId: String
    var thumbnail: String?
    var watchedAt: Date
    var position: Double
    var duration: Double

    init(
        id: Int64? = nil,
        animeId: String,
        episodeId: String,
        animeTitle: String,
        episodeTitle: String,
        episodeNumber: Double,
        sourceId: String,
        thumbnail: String? = nil,
        watchedAt: Date = Date(),
        position: Double = 0,
        duration: Double = 0
    ) {
        self.id = id
        self.animeId = animeId
        self.episodeId = episodeId
        self.animeTitle = animeTitle
        self.episodeTitle = episodeTitle
        self.episodeNumber = episodeNumber
        self.sourceId = sourceId
        self.thumbnail = thumbnail
        self.watchedAt = watchedAt
        self.position = position
        self.duration = duration
    }
}

// MARK: - Library presentation models

struct LibraryEntry: Identifiable, Hashable, Sendable {
    var anime: Anime
    var unreadCount: Int
    var downloadedCount: Int
    var totalEpisodes: Int
    var latestEpisodeNumber: Double?
    var isTracked: Bool
    var trackerProgress: Int?
    var trackerTotal: Int?

    var id: String { anime.id }
}

enum LibraryLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case grid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "Grille"
        case .list: return "Liste"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable, Codable, Sendable {
    case all
    case unread
    case downloaded
    case reading
    case completed
    case tracked
    case favorites
    case pinned

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tous"
        case .unread: return "Non vus"
        case .downloaded: return "Téléchargés"
        case .reading: return "En cours"
        case .completed: return "Terminés"
        case .tracked: return "Trackés"
        case .favorites: return "Favoris"
        case .pinned: return "Épinglés"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .unread: return "circle.badge.exclamationmark"
        case .downloaded: return "arrow.down.circle"
        case .reading: return "play.circle"
        case .completed: return "checkmark.circle"
        case .tracked: return "chart.line.uptrend.xyaxis"
        case .favorites: return "heart"
        case .pinned: return "pin"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable, Codable, Sendable {
    case alphabetical
    case lastSeen
    case dateAdded
    case lastUpdated
    case unreadCount

    var id: String { rawValue }

    var title: String {
        switch self {
        case .alphabetical: return "Alphabétique"
        case .lastSeen: return "Dernier épisode vu"
        case .dateAdded: return "Date d'ajout"
        case .lastUpdated: return "Dernière mise à jour"
        case .unreadCount: return "Épisodes non vus"
        }
    }

    var systemImage: String {
        switch self {
        case .alphabetical: return "textformat.abc"
        case .lastSeen: return "clock.arrow.circlepath"
        case .dateAdded: return "calendar.badge.plus"
        case .lastUpdated: return "arrow.triangle.2.circlepath"
        case .unreadCount: return "number.circle"
        }
    }
}

// MARK: - Statistics

struct WatchStatistics: Sendable {
    var totalWatchTime: TimeInterval = 0
    var episodesWatched: Int = 0
    var animeCompleted: Int = 0
    var animeInLibrary: Int = 0
    var downloadedEpisodes: Int = 0
    var trackedCount: Int = 0
    var activeTrackerCount: Int = 0
    /// Mean tracker score normalized on a 10-point scale (nil when no entry is scored).
    var averageScore: Double? = nil
    var genreBreakdown: [GenreStat] = []
    var scoreBreakdown: [ScoreStat] = []
    var monthlyActivity: [MonthlyStat] = []
    var watchStatusBreakdown: [StatusStat] = []
    var trackerStatusBreakdown: [StatusStat] = []
    var sourceBreakdown: [StatusStat] = []

    struct StatusStat: Identifiable, Hashable, Sendable {
        var label: String
        var count: Int
        var id: String { label }
    }

    struct GenreStat: Identifiable, Hashable, Sendable {
        var genre: String
        var count: Int
        var id: String { genre }
    }

    /// Formatted as days / hours / minutes for the statistics cards and history header.
    static func formatWatchTime(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(max(0, seconds)) / 60
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days) j \(hours) h" : "\(days) j"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h"
        }
        if minutes > 0 { return "\(minutes) min" }
        return "\(Int(max(0, seconds))) s"
    }

    struct ScoreStat: Identifiable, Hashable, Sendable {
        var bucket: String
        var count: Int
        var id: String { bucket }
    }

    struct MonthlyStat: Identifiable, Hashable, Sendable {
        var month: Date
        var episodes: Int
        var seconds: TimeInterval
        var id: Date { month }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let tachianimeLibraryDidChange = Notification.Name("app.tachianime.libraryDidChange")
    static let tachianimeDownloadsDidChange = Notification.Name("app.tachianime.downloadsDidChange")
    static let tachianimeExtensionsDidChange = Notification.Name("app.tachianime.extensionsDidChange")
    static let tachianimeTrackersDidChange = Notification.Name("app.tachianime.trackersDidChange")
    static let tachianimeHistoryDidChange = Notification.Name("app.tachianime.historyDidChange")
}
