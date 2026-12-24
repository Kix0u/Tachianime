import Combine
import CryptoKit
import Foundation
import Network
import SwiftUI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// File-system helpers shared by downloads and their off-main-actor delegates.
enum DownloadStorage {
    static let sessionIdentifier = "app.tachianime.downloads"
    static let userAgent = "Tachianime/1.0 (iOS)"
    static let waitingWiFiMessage = "En attente d'une connexion Wi-Fi."
    static let waitingNetworkMessage = "En attente d'une connexion réseau."

    static func storageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Tachianime", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func itemFolder(for itemId: String) -> URL {
        let digest = SHA256.hash(data: Data(itemId.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return storageDirectory()
            .appendingPathComponent("items", isDirectory: true)
            .appendingPathComponent(hex, isDirectory: true)
    }

    static func isHLS(urlString: String) -> Bool {
        urlString.lowercased().contains("m3u8")
    }

    static func directVideoFileName(forRemoteURL urlString: String) -> String {
        let ext = (URL(string: urlString)?.pathExtension ?? "").lowercased()
        let allowed = ["mp4", "mkv", "webm", "mov", "m4v", "ts"]
        return "video." + (allowed.contains(ext) ? ext : "mp4")
    }

    /// Finds the downloaded direct video file in an item folder, whatever extension was saved.
    static func directVideoFile(in folder: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return entries.first { $0.lastPathComponent.hasPrefix("video.") }
    }

    static func fileSize(_ url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return 0 }
        return Int64(size)
    }

    static func folderSize(_ url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    static func writeMetadata(_ item: DownloadItem) {
        let folder = itemFolder(for: item.id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(item)
            try data.write(to: folder.appendingPathComponent("metadata.json"), options: .atomic)
        } catch {
            // Metadata is a convenience copy; the database is the source of truth.
        }
    }

    /// Downloads external subtitles next to the video and returns sources rewritten to local file URLs.
    static func downloadSubtitles(for item: DownloadItem) async -> [VideoSubtitle] {
        guard !item.subtitles.isEmpty else { return [] }
        let folder = itemFolder(for: item.id).appendingPathComponent("subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var results: [VideoSubtitle] = []
        for (index, subtitle) in item.subtitles.enumerated() {
            if subtitle.url.hasPrefix("file://"),
               let local = URL(string: subtitle.url),
               FileManager.default.fileExists(atPath: local.path) {
                results.append(subtitle)
                continue
            }
            guard let url = URL(string: subtitle.url),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                results.append(subtitle)
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 30)
            for (key, value) in item.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if !item.headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            }
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                results.append(subtitle)
                continue
            }
            var ext = (subtitle.format ?? url.pathExtension).lowercased()
            if !["srt", "vtt", "ass", "ssa"].contains(ext) {
                let prefix = String(data: data.prefix(512), encoding: .utf8)?.lowercased() ?? ""
                if prefix.contains("[script info]") || prefix.contains("dialogue:") {
                    ext = "ass"
                } else if prefix.contains("webvtt") {
                    ext = "vtt"
                } else {
                    ext = "srt"
                }
            }
            let destination = folder.appendingPathComponent("sub_\(index).\(ext)")
            if (try? data.write(to: destination, options: .atomic)) != nil {
                results.append(VideoSubtitle(
                    url: destination.absoluteString,
                    lang: subtitle.lang,
                    label: subtitle.label,
                    format: subtitle.format ?? ext
                ))
            } else {
                results.append(subtitle)
            }
        }
        return results
    }
}

/// Offline download manager: background URLSession for direct files and a native HLS downloader.
@MainActor
final class DownloadManager: NSObject, ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var isQueuePaused = false
    @Published var lastError: String?

    let database: AppDatabase
    let settings: AppSettings

    private let torrents: TorrentStreamService?
    private var fileSession: URLSession!
    private var fileTasks: [String: URLSessionDownloadTask] = [:]
    private var resumeData: [String: Data] = [:]
    private var hlsTasks: [String: Task<Void, Never>] = [:]
    private var hlsControls: [String: DownloadControl] = [:]
    private var torrentTasks: [String: Task<Void, Never>] = [:]
    private var torrentTokens: [String: UUID] = [:]
    private let hlsDownloader = HLSDownloader()
    private var settingsCancellable: AnyCancellable?
    private var pathMonitor: NWPathMonitor?
    private var networkReachable = false
    private var networkIsWiFi = false
    private var lastPersist: [String: Date] = [:]
    private var orphanedDownloadingIds: Set<String> = []

    private struct ReattachedTask: @unchecked Sendable {
        let id: String
        let task: URLSessionDownloadTask
    }

    init(database: AppDatabase, settings: AppSettings, torrents: TorrentStreamService? = nil) {
        self.database = database
        self.settings = settings
        self.torrents = torrents
        super.init()
        configureSession()
        startPathMonitor()
        attachRunningBackgroundTasks()
        settingsCancellable = settings.$revision.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.settings.downloadsWiFiOnly && self.networkReachable && !self.networkIsWiFi {
                    self.pauseActiveDownloadsForWiFiPolicy()
                }
                self.pumpQueue()
            }
        }
    }

    private var maxConcurrent: Int {
        max(1, min(5, settings.downloadsMaxConcurrent))
    }

    /// Reconnects to background URLSession tasks that survived an app relaunch.
    private func attachRunningBackgroundTasks() {
        fileSession.getAllTasks { [weak self] tasks in
            let active: [ReattachedTask] = tasks.compactMap { task in
                guard let download = task as? URLSessionDownloadTask else { return nil }
                let state = download.state
                guard state == .running || state == .suspended,
                      let id = download.taskDescription, !id.isEmpty else { return nil }
                return ReattachedTask(id: id, task: download)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                for entry in active where self.fileTasks[entry.id] == nil {
                    self.fileTasks[entry.id] = entry.task
                }
                self.adoptRunningBackgroundTasks()
            }
        }
    }

    private func adoptRunningBackgroundTasks() {
        for (id, task) in fileTasks where task.state == .running || task.state == .suspended {
            guard orphanedDownloadingIds.contains(id) else { continue }
            guard let item = items.first(where: { $0.id == id }), item.status == .paused else { continue }
            var updated = item
            updated.status = .downloading
            updated.errorMessage = nil
            updateItem(updated)
            orphanedDownloadingIds.remove(id)
        }
        pumpQueue()
    }

    private func configureSession() {
        let configuration = URLSessionConfiguration.background(withIdentifier: DownloadStorage.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        fileSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.networkReachable = reachable
                self.networkIsWiFi = wifi
                if reachable && !wifi && self.settings.downloadsWiFiOnly {
                    self.pauseActiveDownloadsForWiFiPolicy()
                }
                self.pumpQueue()
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.tachianime.downloads.network", qos: .utility))
        self.pathMonitor = monitor
    }

    // MARK: - Public state

    var activeCount: Int {
        items.filter { $0.status == .downloading || $0.status == .queued }.count
    }

    /// Active download queue (downloading, queued and paused entries) ordered for display and drag reordering.
    var queueItems: [DownloadItem] {
        items.filter { Self.isQueueEntry($0.status) }.sorted { lhs, rhs in
            if lhs.queuePosition != rhs.queuePosition { return lhs.queuePosition < rhs.queuePosition }
            return lhs.createdAt < rhs.createdAt
        }
    }

    var totalStorageBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            partial + DownloadStorage.folderSize(DownloadStorage.itemFolder(for: item.id))
        }
    }

    static func storageDirectory() -> URL {
        DownloadStorage.storageDirectory()
    }

    static func pickBestSource(from sources: [VideoSource], preferredQuality: String) -> VideoSource? {
        let valid = sources.filter { $0.resolvedURL != nil }
        guard !valid.isEmpty else { return nil }
        let ranked = valid.enumerated().sorted { lhs, rhs in
            let leftRank = qualityRank(lhs.element.quality)
            let rightRank = qualityRank(rhs.element.quality)
            if leftRank != rightRank { return leftRank > rightRank }
            if lhs.element.isHLS != rhs.element.isHLS { return !lhs.element.isHLS }
            return lhs.offset < rhs.offset
        }.map(\.element)
        let preferred = preferredQuality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !preferred.isEmpty, preferred != "auto" {
            let preferredRank = qualityRank(preferred)
            if let match = ranked.first(where: { source in
                let quality = source.quality.lowercased()
                return quality.contains(preferred) || (preferredRank >= 0 && qualityRank(source.quality) == preferredRank)
            }) {
                return match
            }
        }
        return ranked.first
    }

    private static func qualityRank(_ quality: String) -> Int {
        let value = quality.lowercased()
        if value.contains("2160") || value.contains("4k") { return 5 }
        if value.contains("1440") { return 4 }
        if value.contains("1080") || value.contains("fhd") { return 3 }
        if value.contains("720") { return 2 }
        if value.contains("480") { return 1 }
        if value.contains("360") || value.contains("240") || value.contains("240p") { return 0 }
        return -1
    }

    // MARK: - Loading and persistence

    func load() {
        let stored = (try? database.fetchDownloads()) ?? []
        let originalById = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var loaded = stored

        for index in loaded.indices {
            let id = loaded[index].id
            let hasLiveTask = fileTasks[id] != nil || hlsTasks[id] != nil || torrentTasks[id] != nil
            if loaded[index].status == .downloading {
                // Keep active transfers untouched when load() is triggered by a refresh; only orphaned rows are paused.
                if !hasLiveTask {
                    loaded[index].status = .paused
                    loaded[index].errorMessage = "Téléchargement interrompu. Reprenez pour continuer."
                    orphanedDownloadingIds.insert(id)
                }
            } else if loaded[index].status == .completed {
                let path = loaded[index].localPath ?? ""
                if path.isEmpty || !FileManager.default.fileExists(atPath: path) {
                    // The backup was restored without its media files, or the file was removed outside the app.
                    loaded[index].status = .paused
                    loaded[index].localPath = nil
                    loaded[index].progress = 0
                    loaded[index].bytesReceived = 0
                    loaded[index].completedAt = nil
                    loaded[index].errorMessage = "Fichier local introuvable. Reprenez ou supprimez ce téléchargement."
                    setEpisodeDownloadedFlag(episodeId: loaded[index].episodeId, downloaded: false)
                }
            }
        }
        // Normalize the active queue order (downloading, queued and paused entries).
        let orderedActive = loaded.filter { Self.isQueueEntry($0.status) }.sorted { lhs, rhs in
            if lhs.queuePosition != rhs.queuePosition { return lhs.queuePosition < rhs.queuePosition }
            return lhs.createdAt < rhs.createdAt
        }.map(\.id)
        var normalizedPositions: [String: Int] = [:]
        for (index, id) in orderedActive.enumerated() {
            normalizedPositions[id] = index + 1
        }
        for index in loaded.indices {
            if let position = normalizedPositions[loaded[index].id] {
                loaded[index].queuePosition = position
            }
        }
        items = loaded.sorted(by: Self.sortItems)
        for item in items {
            guard let previous = originalById[item.id] else { continue }
            if previous.status != item.status
                || previous.errorMessage != item.errorMessage
                || previous.localPath != item.localPath
                || previous.queuePosition != item.queuePosition {
                try? database.saveDownload(item)
            }
        }
        postChange()
        pumpQueue()
    }

    func downloadItem(for episodeId: String) -> DownloadItem? {
        items.first(where: { $0.episodeId == episodeId })
    }

    func localURL(for episode: Episode) -> URL? {
        guard let item = items.first(where: { $0.episodeId == episode.id && $0.status == .completed }),
              let path = item.localPath, !path.isEmpty else { return nil }
        return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    // MARK: - Enqueue

    @discardableResult
    func enqueue(anime: Anime, episode: Episode, sources: [VideoSource]) -> DownloadItem? {
        guard let source = Self.pickBestSource(from: sources, preferredQuality: settings.preferredQuality) else {
            lastError = "Aucune source téléchargeable pour cet épisode."
            return nil
        }
        return enqueue(anime: anime, episode: episode, source: source)
    }

    @discardableResult
    func enqueue(anime: Anime, episode: Episode, source: VideoSource) -> DownloadItem? {
        let torrentSource = TorrentStreamService.isTorrentSource(source) || TorrentStreamService.isTorrentURL(source.url)
        guard torrentSource || source.resolvedURL != nil else {
            lastError = "Source vidéo invalide."
            return nil
        }
        if let existing = items.first(where: { $0.episodeId == episode.id }) {
            if existing.status == .completed || existing.status == .downloading || existing.status == .queued {
                // Already downloaded or in the active queue: nothing new to start.
                return nil
            }
            // Paused, failed or cancelled entry: reset it and reuse the same identifier.
            resetInactiveItem(id: existing.id)
        }
        let nextQueuePosition = (items.filter { Self.isQueueEntry($0.status) }.map { $0.queuePosition }.max() ?? 0) + 1
        let item = DownloadItem(
            id: episode.id,
            animeId: anime.id,
            animeTitle: anime.title,
            episodeId: episode.id,
            episodeTitle: episode.title ?? episode.episodeLabel,
            episodeNumber: episode.number,
            sourceId: anime.sourceId,
            remoteURL: source.url,
            localPath: nil,
            quality: source.quality,
            server: source.server,
            headers: source.headers,
            subtitles: source.subtitles,
            status: .queued,
            progress: 0,
            bytesReceived: 0,
            totalBytes: 0,
            errorMessage: nil,
            createdAt: Date(),
            completedAt: nil,
            watched: false,
            queuePosition: nextQueuePosition
        )
        items.removeAll { $0.id == item.id }
        items.append(item)
        items = items.sorted(by: Self.sortItems)
        try? database.saveDownload(item)
        DownloadStorage.writeMetadata(item)
        lastError = nil
        postChange()
        pumpQueue()
        return items.first(where: { $0.id == item.id }) ?? item
    }

    /// Cancels tasks and removes partial files of an inactive entry before it is queued again.
    private func resetInactiveItem(id: String) {
        if let control = hlsControls[id] {
            control.setCancelled()
        }
        hlsTasks[id]?.cancel()
        hlsTasks[id] = nil
        hlsControls[id] = nil
        if let torrentTask = torrentTasks[id] {
            torrentTask.cancel()
            torrentTasks[id] = nil
        }
        torrentTokens.removeValue(forKey: id)
        if let existing = items.first(where: { $0.id == id }), existing.isTorrent || TorrentStreamService.isTorrentURL(existing.remoteURL) {
            torrents?.cancel(sourceURL: existing.remoteURL)
        }
        fileTasks[id]?.cancel()
        fileTasks[id] = nil
        resumeData.removeValue(forKey: id)
        lastPersist.removeValue(forKey: id)
        orphanedDownloadingIds.remove(id)
        try? FileManager.default.removeItem(at: DownloadStorage.itemFolder(for: id))
    }

    // MARK: - Queue

    private func pauseActiveDownloadsForWiFiPolicy() {
        let activeIds = items.filter { $0.status == .downloading }.map { $0.id }
        for id in activeIds {
            pause(id: id)
        }
    }

    private func pumpQueue() {
        guard !isQueuePaused else { return }
        if settings.downloadsWiFiOnly && !networkIsWiFi {
            setWaitingMessage(DownloadStorage.waitingWiFiMessage)
            return
        }
        if !networkReachable {
            setWaitingMessage(DownloadStorage.waitingNetworkMessage)
            return
        }
        clearWaitingMessages()
        var downloading = items.filter { $0.status == .downloading }.count
        guard downloading < maxConcurrent else { return }
        let queued = items.filter { $0.status == .queued }.sorted { lhs, rhs in
            if lhs.queuePosition != rhs.queuePosition { return lhs.queuePosition < rhs.queuePosition }
            return lhs.createdAt < rhs.createdAt
        }
        for item in queued {
            if downloading >= maxConcurrent { break }
            downloading += 1
            if let control = hlsControls[item.id], hlsTasks[item.id] != nil {
                // A paused HLS transfer keeps its task alive; resuming it only needs to release the control.
                control.setPaused(false)
                var updated = item
                updated.status = .downloading
                updated.errorMessage = nil
                updateItem(updated)
                continue
            }
            start(item)
        }
    }

    private func setWaitingMessage(_ message: String) {
        for index in items.indices where items[index].status == .queued && items[index].errorMessage != message {
            items[index].errorMessage = message
        }
    }

    private func clearWaitingMessages() {
        let waiting = [DownloadStorage.waitingWiFiMessage, DownloadStorage.waitingNetworkMessage]
        for index in items.indices where items[index].status == .queued {
            if let message = items[index].errorMessage, waiting.contains(message) {
                items[index].errorMessage = nil
            }
        }
    }

    private func start(_ item: DownloadItem) {
        guard fileTasks[item.id] == nil, hlsTasks[item.id] == nil, torrentTasks[item.id] == nil else { return }
        if item.isTorrent || TorrentStreamService.isTorrentURL(item.remoteURL) {
            var updated = item
            updated.status = .downloading
            updated.errorMessage = nil
            updateItem(updated)
            startTorrent(updated)
            return
        }
        guard let url = URL(string: item.remoteURL), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            markFailed(id: item.id, message: "URL de téléchargement invalide.")
            return
        }
        var updated = item
        updated.status = .downloading
        updated.errorMessage = nil

        if DownloadStorage.isHLS(urlString: updated.remoteURL) {
            updateItem(updated)
            startHLS(updated)
        } else {
            let resumeFile = resumeFileURL(updated.id)
            let data = resumeData[updated.id] ?? (try? Data(contentsOf: resumeFile))
            if let data, !data.isEmpty {
                resumeData[updated.id] = data
            } else {
                updated.progress = 0
                updated.bytesReceived = 0
                try? FileManager.default.removeItem(at: resumeFile)
            }
            updateItem(updated)
            startDirect(updated, url: url)
        }
    }

    // MARK: - Torrent downloads

    private func startTorrent(_ item: DownloadItem) {
        let id = item.id
        guard let torrents else {
            markFailed(id: id, message: "Le moteur torrent natif n'est pas disponible.")
            return
        }
        torrentTasks[id]?.cancel()
        let token = UUID()
        torrentTokens[id] = token
        let folder = DownloadStorage.itemFolder(for: id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = VideoSource(
            url: item.remoteURL,
            quality: item.quality,
            server: item.server,
            type: "torrent",
            headers: item.headers,
            subtitles: item.subtitles
        )
        torrentTasks[id] = Task { [weak self] in
            do {
                let localURL = try await torrents.download(source: source, to: folder) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.handleTorrentProgress(id: id, token: token, fraction: fraction)
                    }
                }
                if Task.isCancelled { return }
                self?.finishTorrentDownload(id: id, token: token, localURL: localURL)
            } catch is CancellationError {
                self?.finishTorrentFailure(id: id, token: token, message: nil)
            } catch {
                self?.finishTorrentFailure(id: id, token: token, message: error.localizedDescription)
            }
        }
    }

    private func handleTorrentProgress(id: String, token: UUID, fraction: Double) {
        guard torrentTokens[id] == token else { return }
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == .downloading else { return }
        var item = items[index]
        item.progress = min(max(fraction, 0), 0.999)
        item.errorMessage = nil
        let now = Date()
        let shouldPersist = now.timeIntervalSince(lastPersist[id] ?? .distantPast) > 1.5
        if shouldPersist { lastPersist[id] = now }
        updateItem(item, persist: shouldPersist, notify: shouldPersist)
    }

    private func finishTorrentDownload(id: String, token: UUID, localURL: URL) {
        guard torrentTokens[id] == token else { return }
        torrentTokens.removeValue(forKey: id)
        torrentTasks[id] = nil
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard item.status == .downloading else {
            pumpQueue()
            return
        }
        Task { @MainActor [weak self] in
            await self?.completeItem(id: id, localURL: localURL)
        }
    }

    private func finishTorrentFailure(id: String, token: UUID, message: String?) {
        guard torrentTokens[id] == token else { return }
        torrentTokens.removeValue(forKey: id)
        torrentTasks[id] = nil
        guard let item = items.first(where: { $0.id == id }) else { return }
        if item.status == .paused || item.status == .cancelled || item.status == .completed {
            pumpQueue()
            return
        }
        let text: String
        if let message, !message.isEmpty {
            text = message
        } else {
            text = "Téléchargement torrent interrompu."
        }
        markFailed(id: id, message: text)
    }

    // MARK: - Direct file downloads

    private func startDirect(_ item: DownloadItem, url: URL) {
        let folder = DownloadStorage.itemFolder(for: item.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: item.id) {
            try? FileManager.default.removeItem(at: resumeFileURL(item.id))
            task = fileSession.downloadTask(withResumeData: data)
        } else {
            var request = URLRequest(url: url, timeoutInterval: 60)
            for (key, value) in item.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if !item.headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
                request.setValue(DownloadStorage.userAgent, forHTTPHeaderField: "User-Agent")
            }
            task = fileSession.downloadTask(with: request)
        }
        task.taskDescription = item.id
        fileTasks[item.id] = task
        task.resume()
    }

    private func resumeFileURL(_ id: String) -> URL {
        DownloadStorage.itemFolder(for: id).appendingPathComponent("resume.data")
    }

    private func storeResumeData(_ data: Data, for id: String) {
        resumeData[id] = data
        let folder = DownloadStorage.itemFolder(for: id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: resumeFileURL(id), options: .atomic)
    }

    private func handleDirectProgress(id: String, written: Int64, expected: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == .downloading else { return }
        var item = items[index]
        item.bytesReceived = max(0, written)
        if expected > 0 {
            item.totalBytes = expected
            item.progress = min(max(Double(written) / Double(expected), 0), 0.999)
        }
        let now = Date()
        let shouldPersist = now.timeIntervalSince(lastPersist[id] ?? .distantPast) > 1.5
        if shouldPersist { lastPersist[id] = now }
        updateItem(item, persist: shouldPersist, notify: shouldPersist)
    }

    private func handleDirectFileReady(id: String) async {
        guard let existing = items.first(where: { $0.id == id }) ?? (try? database.fetchDownload(id: id)) else { return }
        if existing.status == .cancelled { return }
        if items.first(where: { $0.id == id }) == nil {
            items.append(existing)
        }
        let folder = DownloadStorage.itemFolder(for: id)
        let expected = folder.appendingPathComponent(DownloadStorage.directVideoFileName(forRemoteURL: existing.remoteURL))
        let destination: URL
        if FileManager.default.fileExists(atPath: expected.path) {
            destination = expected
        } else if let fallback = DownloadStorage.directVideoFile(in: folder) {
            // Resumed background tasks may not expose their original request URL, so the saved extension can differ.
            destination = fallback
        } else {
            markFailed(id: id, message: "Fichier téléchargé introuvable.")
            return
        }
        await completeItem(id: id, localURL: destination)
    }

    private func handleDirectError(id: String, message: String, resumeData data: Data?, isCancelled: Bool) {
        guard var current = items.first(where: { $0.id == id }) ?? (try? database.fetchDownload(id: id)) else { return }
        if current.status == .paused {
            fileTasks[id] = nil
            if let data { storeResumeData(data, for: id) }
            if items.first(where: { $0.id == id }) == nil { updateItem(current, notify: false) }
            postChange()
            pumpQueue()
            return
        }
        if current.status == .cancelled || current.status == .completed {
            fileTasks[id] = nil
            orphanedDownloadingIds.remove(id)
            postChange()
            pumpQueue()
            return
        }
        fileTasks[id] = nil
        orphanedDownloadingIds.remove(id)
        if isCancelled {
            // Unexpected system cancellation (not a user pause or cancel): keep the resume data so the user can resume.
            if let data { storeResumeData(data, for: id) }
            current.status = .paused
            current.errorMessage = "Téléchargement interrompu. Reprenez pour continuer."
            updateItem(current)
            postChange()
            pumpQueue()
            return
        }
        current.status = .failed
        current.errorMessage = message
        hlsTasks[id] = nil
        hlsControls[id] = nil
        updateItem(current)
        lastError = message
        pumpQueue()
    }

    // MARK: - HLS downloads

    private func startHLS(_ item: DownloadItem) {
        let id = item.id
        hlsTasks[id]?.cancel()
        let control = DownloadControl()
        hlsControls[id] = control
        let folder = DownloadStorage.itemFolder(for: id)
        let downloader = hlsDownloader
        hlsTasks[id] = Task { [weak self] in
            let result = await downloader.download(item: item, to: folder, control: control) { [weak self] progress, received, total in
                await self?.handleHLSProgressIfCurrent(id: id, control: control, progress: progress, received: received, total: total)
            }
            self?.finishHLSDownload(id: id, result: result, control: control)
        }
    }

    private func handleHLSProgressIfCurrent(id: String, control: DownloadControl, progress: Double, received: Int64, total: Int64) {
        guard hlsControls[id] === control else { return }
        handleHLSProgress(id: id, progress: progress, received: received, total: total)
    }

    private func handleHLSProgress(id: String, progress: Double, received: Int64, total: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == .downloading else { return }
        var item = items[index]
        item.progress = min(max(progress, 0), 0.999)
        item.bytesReceived = max(0, received)
        if total > 0 { item.totalBytes = total }
        item.errorMessage = nil
        let now = Date()
        let shouldPersist = now.timeIntervalSince(lastPersist[id] ?? .distantPast) > 1.5
        if shouldPersist { lastPersist[id] = now }
        updateItem(item, persist: shouldPersist, notify: shouldPersist)
    }

    private func finishHLSDownload(id: String, result: HLSDownloadResult, control: DownloadControl) {
        guard let currentControl = hlsControls[id], currentControl === control else { return }
        hlsControls[id] = nil
        hlsTasks[id] = nil
        guard let item = items.first(where: { $0.id == id }) else { return }
        if result.cancelled {
            if item.status != .cancelled {
                var updated = item
                updated.status = .cancelled
                updateItem(updated)
            }
            pumpQueue()
            return
        }
        if let error = result.error {
            if item.status == .paused || item.status == .cancelled {
                pumpQueue()
                return
            }
            markFailed(id: id, message: error)
            return
        }
        guard let localPlaylist = result.localPlaylist else {
            markFailed(id: id, message: "Téléchargement HLS incomplet.")
            return
        }
        Task { @MainActor [weak self] in
            await self?.completeItem(id: id, localURL: localPlaylist)
        }
    }

    // MARK: - Completion

    private func completeItem(id: String, localURL: URL) async {
        guard let existing = items.first(where: { $0.id == id }) ?? (try? database.fetchDownload(id: id)) else { return }
        if existing.status == .cancelled { return }
        if items.first(where: { $0.id == id }) == nil {
            items.append(existing)
        }
        let localSubtitles = await DownloadStorage.downloadSubtitles(for: existing)
        var item = items.first(where: { $0.id == id }) ?? existing
        if item.status == .cancelled { return }
        item.localPath = localURL.path
        item.subtitles = localSubtitles
        item.status = .completed
        item.progress = 1
        item.completedAt = Date()
        item.errorMessage = nil
        let folderBytes = DownloadStorage.folderSize(DownloadStorage.itemFolder(for: id))
        let finalBytes = max(folderBytes, item.bytesReceived)
        if item.totalBytes <= 0 || finalBytes > item.totalBytes {
            item.totalBytes = finalBytes
        }
        item.bytesReceived = item.totalBytes
        updateItem(item)
        try? FileManager.default.removeItem(at: resumeFileURL(id))
        resumeData.removeValue(forKey: id)
        fileTasks[id] = nil
        orphanedDownloadingIds.remove(id)
        setEpisodeDownloadedFlag(episodeId: item.episodeId, downloaded: true)
        pumpQueue()
    }

    private func markFailed(id: String, message: String) {
        guard var current = items.first(where: { $0.id == id }) ?? (try? database.fetchDownload(id: id)) else { return }
        if current.status == .paused || current.status == .cancelled || current.status == .completed { return }
        current.status = .failed
        current.errorMessage = message
        fileTasks[id] = nil
        hlsTasks[id] = nil
        hlsControls[id] = nil
        torrentTasks[id]?.cancel()
        torrentTasks[id] = nil
        torrentTokens.removeValue(forKey: id)
        if current.isTorrent || TorrentStreamService.isTorrentURL(current.remoteURL) {
            torrents?.cancel(sourceURL: current.remoteURL)
        }
        orphanedDownloadingIds.remove(id)
        updateItem(current)
        lastError = message
        pumpQueue()
    }

    // MARK: - User actions

    func pause(id: String) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        guard item.status == .downloading || item.status == .queued else { return }
        item.status = .paused
        item.errorMessage = nil
        updateItem(item)
        if let torrentTask = torrentTasks[id] {
            torrentTask.cancel()
            torrentTasks[id] = nil
            torrentTokens.removeValue(forKey: id)
            torrents?.cancel(sourceURL: item.remoteURL)
        } else if let control = hlsControls[id], hlsTasks[id] != nil {
            control.setPaused(true)
        } else if let task = fileTasks[id] {
            fileTasks[id] = nil
            task.cancel(byProducingResumeData: { [weak self] data in
                guard let data else { return }
                Task { @MainActor [weak self] in
                    self?.storeResumeData(data, for: id)
                }
            })
        }
        pumpQueue()
    }

    func resume(id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard item.status == .paused || item.status == .failed || item.status == .cancelled else { return }
        if item.status == .paused, hlsControls[id] != nil, hlsTasks[id] != nil {
            // Re-enter the queue so the concurrency limit stays enforced before the paused HLS task resumes.
            var updated = item
            updated.status = .queued
            updated.errorMessage = nil
            updateItem(updated)
            pumpQueue()
            return
        }
        var updated = item
        updated.status = .queued
        updated.errorMessage = nil
        updateItem(updated)
        pumpQueue()
    }

    func cancel(id: String) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        guard item.status != .completed else { return }
        if let torrentTask = torrentTasks[id] {
            torrentTask.cancel()
            torrentTasks[id] = nil
            torrentTokens.removeValue(forKey: id)
            torrents?.cancel(sourceURL: item.remoteURL)
        }
        if let control = hlsControls[id] {
            control.setCancelled()
        }
        hlsTasks[id]?.cancel()
        hlsTasks[id] = nil
        hlsControls[id] = nil
        fileTasks[id]?.cancel()
        fileTasks[id] = nil
        resumeData.removeValue(forKey: id)
        orphanedDownloadingIds.remove(id)
        try? FileManager.default.removeItem(at: resumeFileURL(id))
        item.status = .cancelled
        item.errorMessage = nil
        updateItem(item)
        pumpQueue()
    }

    func retry(id: String) {
        guard let item = items.first(where: { $0.id == id }), item.status == .failed || item.status == .cancelled else { return }
        torrentTasks[id]?.cancel()
        torrentTasks[id] = nil
        torrentTokens.removeValue(forKey: id)
        var updated = item
        updated.status = .queued
        updated.errorMessage = nil
        if !DownloadStorage.isHLS(urlString: updated.remoteURL) {
            updated.progress = 0
            updated.bytesReceived = 0
            resumeData.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: resumeFileURL(id))
        }
        updateItem(updated)
        pumpQueue()
    }

    func remove(id: String, deleteFile: Bool = true) {
        if let torrentTask = torrentTasks[id] {
            torrentTask.cancel()
            torrentTasks[id] = nil
        }
        torrentTokens.removeValue(forKey: id)
        if let removedTorrent = items.first(where: { $0.id == id }), removedTorrent.isTorrent || TorrentStreamService.isTorrentURL(removedTorrent.remoteURL) {
            torrents?.cancel(sourceURL: removedTorrent.remoteURL)
        }
        if let control = hlsControls[id] {
            control.setCancelled()
        }
        hlsTasks[id]?.cancel()
        hlsTasks[id] = nil
        hlsControls[id] = nil
        fileTasks[id]?.cancel()
        fileTasks[id] = nil
        resumeData.removeValue(forKey: id)
        lastPersist.removeValue(forKey: id)
        orphanedDownloadingIds.remove(id)
        let removed = items.first(where: { $0.id == id })
        items.removeAll { $0.id == id }
        try? database.deleteDownload(id: id)
        if deleteFile {
            try? FileManager.default.removeItem(at: DownloadStorage.itemFolder(for: id))
            if let removed, removed.status == .completed {
                setEpisodeDownloadedFlag(episodeId: removed.episodeId, downloaded: false)
            }
        }
        postChange()
        pumpQueue()
    }

    func setWatched(id: String) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        item.watched = true
        updateItem(item)
        if settings.autoRemoveDownloadedAfterWatching, item.status == .completed {
            remove(id: id, deleteFile: true)
        }
    }

    // MARK: - Queue controls

    func setQueuePaused(_ paused: Bool) {
        if paused {
            pauseAll()
        } else {
            resumeAll()
        }
    }

    func pauseAll() {
        guard !isQueuePaused else { return }
        isQueuePaused = true
        let activeIds = items.filter { $0.status == .downloading || $0.status == .queued }.map(\.id)
        for id in activeIds {
            pause(id: id)
        }
        postChange()
    }

    func resumeAll() {
        isQueuePaused = false
        let paused = items.filter { $0.status == .paused }.sorted { lhs, rhs in
            if lhs.queuePosition != rhs.queuePosition { return lhs.queuePosition < rhs.queuePosition }
            return lhs.createdAt < rhs.createdAt
        }
        for item in paused {
            var updated = item
            updated.status = .queued
            updated.errorMessage = nil
            updateItem(updated, persist: true, notify: false)
        }
        postChange()
        pumpQueue()
    }

    func cancelAll() {
        let ids = items.filter { Self.isQueueEntry($0.status) }.map(\.id)
        for id in ids {
            cancel(id: id)
        }
        postChange()
    }

    func cancelAnime(animeId: String) {
        let ids = items.filter { $0.animeId == animeId && Self.isQueueEntry($0.status) }.map(\.id)
        for id in ids {
            cancel(id: id)
        }
        postChange()
    }

    func moveToTop(id: String) {
        var ordered = queueItems.map(\.id)
        guard let index = ordered.firstIndex(of: id), index > 0 else { return }
        ordered.remove(at: index)
        ordered.insert(id, at: 0)
        applyQueueOrder(ordered)
    }

    func moveToBottom(id: String) {
        var ordered = queueItems.map(\.id)
        guard let index = ordered.firstIndex(of: id), index < ordered.count - 1 else { return }
        ordered.remove(at: index)
        ordered.append(id)
        applyQueueOrder(ordered)
    }

    /// Moves `id` to `destinationIndex` in the active queue (0 is the head of the queue).
    func reorder(id: String, to destinationIndex: Int) {
        var ordered = queueItems.map(\.id)
        guard let index = ordered.firstIndex(of: id) else { return }
        ordered.remove(at: index)
        let target = min(max(destinationIndex, 0), ordered.count)
        ordered.insert(id, at: target)
        applyQueueOrder(ordered)
    }

    private func applyQueueOrder(_ orderedIDs: [String]) {
        guard !orderedIDs.isEmpty else { return }
        var changed = false
        for (index, id) in orderedIDs.enumerated() {
            guard let itemIndex = items.firstIndex(where: { $0.id == id }) else { continue }
            let newPosition = index + 1
            guard items[itemIndex].queuePosition != newPosition else { continue }
            items[itemIndex].queuePosition = newPosition
            try? database.saveDownload(items[itemIndex])
            DownloadStorage.writeMetadata(items[itemIndex])
            changed = true
        }
        items = items.sorted(by: Self.sortItems)
        if changed {
            postChange()
            pumpQueue()
        }
    }

    // MARK: - Helpers

    private func updateItem(_ item: DownloadItem, persist: Bool = true, notify: Bool = true) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        items = items.sorted(by: Self.sortItems)
        if persist {
            try? database.saveDownload(item)
            DownloadStorage.writeMetadata(item)
        }
        if notify {
            postChange()
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: .tachianimeDownloadsDidChange, object: nil)
    }

    private func setEpisodeDownloadedFlag(episodeId: String, downloaded: Bool) {
        guard var episode = try? database.fetchEpisode(id: episodeId) else { return }
        guard episode.downloaded != downloaded else { return }
        episode.downloaded = downloaded
        try? database.saveEpisode(episode)
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
    }

    private static func sortItems(_ lhs: DownloadItem, _ rhs: DownloadItem) -> Bool {
        let leftRank = statusRank(lhs.status)
        let rightRank = statusRank(rhs.status)
        if leftRank != rightRank { return leftRank < rightRank }
        if leftRank <= 2 {
            if lhs.queuePosition != rhs.queuePosition { return lhs.queuePosition < rhs.queuePosition }
            return lhs.createdAt < rhs.createdAt
        }
        return lhs.createdAt > rhs.createdAt
    }

    private static func isQueueEntry(_ status: DownloadStatus) -> Bool {
        status == .queued || status == .downloading || status == .paused
    }

    private static func statusRank(_ status: DownloadStatus) -> Int {
        switch status {
        case .downloading: return 0
        case .queued: return 1
        case .paused: return 2
        case .completed: return 3
        case .failed: return 4
        case .cancelled: return 5
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor [weak self] in
            self?.handleDirectProgress(id: id, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let message = "HTTP \(http.statusCode) lors du téléchargement."
            Task { @MainActor [weak self] in
                self?.handleDirectError(id: id, message: message, resumeData: nil, isCancelled: false)
            }
            return
        }
        let remote = downloadTask.originalRequest?.url?.absoluteString
            ?? downloadTask.currentRequest?.url?.absoluteString
            ?? downloadTask.response?.url?.absoluteString
            ?? ""
        let folder = DownloadStorage.itemFolder(for: id)
        let destination = folder.appendingPathComponent(DownloadStorage.directVideoFileName(forRemoteURL: remote))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            Task { @MainActor [weak self] in
                await self?.handleDirectFileReady(id: id)
            }
        } catch {
            let message = "Écriture impossible : \(error.localizedDescription)"
            Task { @MainActor [weak self] in
                self?.markFailed(id: id, message: message)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        guard let id = downloadTask.taskDescription else { return }
        let nsError = error as NSError
        let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let isCancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.handleDirectError(id: id, message: message, resumeData: resume, isCancelled: isCancelled)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? DownloadStorage.sessionIdentifier
        guard let handler = BackgroundSessionRegistry.shared.takeHandler(for: identifier) else { return }
        DispatchQueue.main.async {
            handler.run()
        }
    }
}
