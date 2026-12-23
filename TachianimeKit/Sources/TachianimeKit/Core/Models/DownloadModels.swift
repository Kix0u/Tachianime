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
    /// Position in the ordered download queue. Lower values are processed first.
    var queuePosition: Int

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
        watched: Bool = false,
        queuePosition: Int = 0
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
        self.queuePosition = queuePosition
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        animeId = try container.decode(String.self, forKey: .animeId)
        animeTitle = try container.decode(String.self, forKey: .animeTitle)
        episodeId = try container.decode(String.self, forKey: .episodeId)
        episodeTitle = try container.decode(String.self, forKey: .episodeTitle)
        episodeNumber = try container.decode(Double.self, forKey: .episodeNumber)
        sourceId = try container.decode(String.self, forKey: .sourceId)
        remoteURL = try container.decode(String.self, forKey: .remoteURL)
        localPath = try container.decodeIfPresent(String.self, forKey: .localPath)
        quality = try container.decodeIfPresent(String.self, forKey: .quality) ?? "Auto"
        server = try container.decodeIfPresent(String.self, forKey: .server)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        subtitles = try container.decodeIfPresent([VideoSubtitle].self, forKey: .subtitles) ?? []
        status = try container.decodeIfPresent(DownloadStatus.self, forKey: .status) ?? .queued
        progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        bytesReceived = try container.decodeIfPresent(Int64.self, forKey: .bytesReceived) ?? 0
        totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        watched = try container.decodeIfPresent(Bool.self, forKey: .watched) ?? false
        queuePosition = try container.decodeIfPresent(Int.self, forKey: .queuePosition) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(animeId, forKey: .animeId)
        try container.encode(animeTitle, forKey: .animeTitle)
        try container.encode(episodeId, forKey: .episodeId)
        try container.encode(episodeTitle, forKey: .episodeTitle)
        try container.encode(episodeNumber, forKey: .episodeNumber)
        try container.encode(sourceId, forKey: .sourceId)
        try container.encode(remoteURL, forKey: .remoteURL)
        try container.encodeIfPresent(localPath, forKey: .localPath)
        try container.encode(quality, forKey: .quality)
        try container.encodeIfPresent(server, forKey: .server)
        try container.encode(headers, forKey: .headers)
        try container.encode(subtitles, forKey: .subtitles)
        try container.encode(status, forKey: .status)
        try container.encode(progress, forKey: .progress)
        try container.encode(bytesReceived, forKey: .bytesReceived)
        try container.encode(totalBytes, forKey: .totalBytes)
        try container.encodeIfPresent(errorMessage, forKey: .errorMessage)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(completedAt, forKey: .completedAt)
        try container.encode(watched, forKey: .watched)
        try container.encode(queuePosition, forKey: .queuePosition)
    }

    private enum CodingKeys: String, CodingKey {
        case id, animeId, animeTitle, episodeId, episodeTitle, episodeNumber, sourceId, remoteURL
        case localPath, quality, server, headers, subtitles, status, progress, bytesReceived, totalBytes
        case errorMessage, createdAt, completedAt, watched, queuePosition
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

    /// True when the remote source is a magnet link or a .torrent file handled by the torrent engine.
    var isTorrent: Bool {
        let lower = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("magnet:") || lower.hasSuffix(".torrent") || lower.contains(".torrent?")
    }
}
