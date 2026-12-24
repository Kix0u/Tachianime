import Foundation

// MARK: - Tracker services

enum TrackerService: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case anilist
    case myanimelist
    case kitsu
    case simkl
    case shikimori

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .anilist: return "AniList"
        case .myanimelist: return "MyAnimeList"
        case .kitsu: return "Kitsu"
        case .simkl: return "Simkl"
        case .shikimori: return "Shikimori"
        }
    }

    var shortName: String {
        switch self {
        case .anilist: return "AL"
        case .myanimelist: return "MAL"
        case .kitsu: return "Ki"
        case .simkl: return "Si"
        case .shikimori: return "Sh"
        }
    }

    var colorHex: String {
        switch self {
        case .anilist: return "#02A9FF"
        case .myanimelist: return "#2E51A2"
        case .kitsu: return "#F75239"
        case .simkl: return "#D5332E"
        case .shikimori: return "#343434"
        }
    }

    /// Maximum score supported by the service (AniList, MAL and Kitsu use 100 internally, Simkl uses 10, Shikimori 10).
    var maximumScore: Double {
        switch self {
        case .anilist, .myanimelist, .kitsu: return 100
        case .simkl, .shikimori: return 10
        }
    }

    var defaultScoreStep: Double {
        switch self {
        case .simkl, .shikimori: return 1
        case .anilist, .kitsu: return 0.5
        case .myanimelist: return 1
        }
    }

    var needsClientSecret: Bool {
        switch self {
        case .anilist, .simkl, .myanimelist: return false
        case .kitsu, .shikimori: return true
        }
    }

    /// Per-service OAuth redirect registered in the app URL types (`tachianime://oauth/<service>`).
    var redirectURI: String { "tachianime://oauth/\(rawValue)" }

    /// Native score format exposed by the service.
    var scoreFormat: TrackerScoreFormat {
        switch self {
        case .anilist, .myanimelist: return .points100
        case .kitsu: return .stars5
        case .simkl, .shikimori: return .points10
        }
    }
}

/// Score widget used by the tracking sheet for each service.
enum TrackerScoreFormat: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case points10
    case points100
    case stars5
    case emoji5

    var id: String { rawValue }

    var maximum: Double {
        switch self {
        case .points10, .stars5, .emoji5: return 10
        case .points100: return 100
        }
    }

    var title: String {
        switch self {
        case .points10: return "Note sur 10"
        case .points100: return "Note sur 100"
        case .stars5: return "Étoiles (5)"
        case .emoji5: return "Émojis (5)"
        }
    }

    /// Converts a stored 0…maximumScore score to the widget value.
    func widgetValue(forScore score: Double, service: TrackerService) -> Double {
        let normalized = service.maximumScore > 0 ? min(max(score, 0), service.maximumScore) / service.maximumScore : 0
        switch self {
        case .points10: return normalized * 10
        case .points100: return normalized * 100
        case .stars5, .emoji5: return normalized * 5
        }
    }

    /// Converts a widget value back to the service score scale (0…maximumScore).
    func serviceScore(fromWidget value: Double, service: TrackerService) -> Double {
        let clamped = min(max(value, 0), maximum)
        return service.maximumScore * clamped / maximum
    }
}

enum TrackerStatus: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case current
    case planning
    case completed
    case dropped
    case paused
    case repeating

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .current: return "En cours"
        case .planning: return "À voir"
        case .completed: return "Terminé"
        case .dropped: return "Abandonné"
        case .paused: return "En pause"
        case .repeating: return "Revoir"
        }
    }

    var systemImage: String {
        switch self {
        case .current: return "play.circle.fill"
        case .planning: return "bookmark.fill"
        case .completed: return "checkmark.seal.fill"
        case .dropped: return "xmark.circle.fill"
        case .paused: return "pause.circle.fill"
        case .repeating: return "arrow.clockwise.circle.fill"
        }
    }
}

// MARK: - Link between a library anime and a tracker entry

struct TrackerLink: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var animeId: String
    var tracker: TrackerService
    var remoteId: String
    var remoteTitle: String?
    var status: TrackerStatus
    var score: Double
    var progress: Int
    var totalEpisodes: Int?
    var startDate: Date?
    var finishDate: Date?
    var lastSyncedAt: Date?
    var enabled: Bool

    init(
        id: String? = nil,
        animeId: String,
        tracker: TrackerService,
        remoteId: String,
        remoteTitle: String? = nil,
        status: TrackerStatus = .current,
        score: Double = 0,
        progress: Int = 0,
        totalEpisodes: Int? = nil,
        startDate: Date? = nil,
        finishDate: Date? = nil,
        lastSyncedAt: Date? = nil,
        enabled: Bool = true
    ) {
        self.id = id ?? TrackerLink.makeID(animeId: animeId, tracker: tracker)
        self.animeId = animeId
        self.tracker = tracker
        self.remoteId = remoteId
        self.remoteTitle = remoteTitle
        self.status = status
        self.score = score
        self.progress = progress
        self.totalEpisodes = totalEpisodes
        self.startDate = startDate
        self.finishDate = finishDate
        self.lastSyncedAt = lastSyncedAt
        self.enabled = enabled
    }

    static func makeID(animeId: String, tracker: TrackerService) -> String {
        "\(animeId)|\(tracker.rawValue)"
    }
}

// MARK: - Accounts and remote search results

struct TrackerAccount: Codable, Hashable, Sendable {
    var tracker: TrackerService
    var username: String?
    var avatarURL: String?
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var remoteUserId: String?

    init(
        tracker: TrackerService,
        username: String? = nil,
        avatarURL: String? = nil,
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        remoteUserId: String? = nil
    ) {
        self.tracker = tracker
        self.username = username
        self.avatarURL = avatarURL
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.remoteUserId = remoteUserId
    }
}

struct RemoteTrackerResult: Identifiable, Hashable, Sendable {
    var remoteId: String
    var title: String
    var coverURL: String?
    var episodes: Int?
    var format: String?
    var year: Int?
    var synopsis: String?

    var id: String { remoteId }

    init(
        remoteId: String,
        title: String,
        coverURL: String? = nil,
        episodes: Int? = nil,
        format: String? = nil,
        year: Int? = nil,
        synopsis: String? = nil
    ) {
        self.remoteId = remoteId
        self.title = title
        self.coverURL = coverURL
        self.episodes = episodes
        self.format = format
        self.year = year
        self.synopsis = synopsis
    }
}

enum TrackerError: LocalizedError, Sendable {
    case notAuthenticated(TrackerService)
    case missingClientID(TrackerService)
    case missingClientSecret(TrackerService)
    case invalidCredentials(TrackerService)
    case cancelled
    case network(String)
    case api(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case let .notAuthenticated(service): return "Connectez-vous à \(service.displayName) dans les réglages."
        case let .missingClientID(service): return "Renseignez l'identifiant client \(service.displayName) dans les réglages des trackers."
        case let .missingClientSecret(service): return "Renseignez le secret client \(service.displayName) dans les réglages des trackers."
        case let .invalidCredentials(service): return "Identifiants \(service.displayName) refusés."
        case .cancelled: return "Connexion annulée."
        case let .network(message): return "Erreur réseau : \(message)"
        case let .api(message): return "Erreur de l'API : \(message)"
        case .invalidResponse: return "Réponse de l'API illisible."
        }
    }
}
