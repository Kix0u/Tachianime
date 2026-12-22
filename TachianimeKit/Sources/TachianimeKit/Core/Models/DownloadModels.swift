import Foundation

enum DownloadStatus: String, Codable, Sendable {
    case queued
    case downloading
    case paused
    case completed
    case failed
    case cancelled

    var displayName: String {
        switch self {
        case .queued: return "En attente"
        case .downloading: return "Téléchargement"
        case .paused: return "En pause"
        case .completed: return "Terminé"
        case .failed: return "Échec"
        case .cancelled: return "Annulé"
        }
    }

    var isActive: Bool {
        self == .queued || self == .downloading
    }
}

struct DownloadItem: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var animeId: String
    var animeTitle: String
    var episodeId: String
    var episodeTitle: String
    var episodeNumber: Double
    var sourceId: String
    var remoteURL: String
    var localPath: String?
    var quality: String
    var server: String?
    var headers: [String: String]
    var subtitles: [VideoSubtitle]
    var status: DownloadStatus
    var progress: Double
    var bytesReceived: Int64
    var totalBytes: Int64
    var errorMessage: String?
    var createdAt: Date
    var completedAt: Date?
    var watched: Bool

    init(
        id: String? = nil,
        animeId: String,
        animeTitle: String,
        episodeId: String,
        episodeTitle: String,
        episodeNumber: Double,
        sourceId: String,
        remoteURL: String,
        localPath: String? = nil,
        quality: String = "Auto",
        server: String? = nil,
        headers: [String: String] = [:],
        subtitles: [VideoSubtitle] = [],
        status: DownloadStatus = .queued,
        progress: Double = 0,
        bytesReceived: Int64 = 0,
        totalBytes: Int64 = 0,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        watched: Bool = false
    ) {
        self.id = id ?? episodeId
        self.animeId = animeId
        self.animeTitle = animeTitle
        self.episodeId = episodeId
        self.episodeTitle = episodeTitle
        self.episodeNumber = episodeNumber
        self.sourceId = sourceId
        self.remoteURL = remoteURL
        self.localPath = localPath
        self.quality = quality
        self.server = server
        self.headers = headers
        self.subtitles = subtitles
        self.status = status
        self.progress = progress
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.watched = watched
    }

    var episodeLabel: String {
        if episodeNumber.rounded() == episodeNumber {
            return "Épisode \(Int(episodeNumber))"
        }
        return String(format: "Épisode %.1f", episodeNumber)
    }

    var localFileURL: URL? {
        guard let localPath, !localPath.isEmpty else { return nil }
        return URL(fileURLWithPath: localPath)
    }

    var displayTitle: String {
        "\(animeTitle) · \(episodeLabel)"
    }
}
