import CommonCrypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HLSError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .message(text): return text
        }
    }
}

struct HLSByteRange: Sendable {
    var offset: Int64
    var length: Int64
}

struct HLSKey: Sendable {
    var url: URL
    var iv: Data?
}

struct HLSSegment: Sendable {
    var url: URL
    var duration: Double
    var sequence: Int
    var key: HLSKey?
    var map: URL?
    var byteRange: HLSByteRange?
    var discontinuity: Bool = false
}

struct HLSMediaPlaylist: Sendable {
    var segments: [HLSSegment]
    var targetDuration: Int
    var endList: Bool
    var unsupportedFeature: String? = nil
}

struct HLSDownloadResult: Sendable {
    var localPlaylist: URL?
    var error: String?
    var cancelled: Bool = false
}

/// One `EXT-X-MEDIA` alternative rendition (separate audio or subtitle track) of an HLS master playlist.
struct HLSMediaRendition: Sendable {
    var type: String
    var groupId: String
    var name: String
    var language: String?
    var isDefault: Bool
    var isAutoSelect: Bool
    var isForced: Bool
    var channels: String?
    var url: URL?
}

/// One `EXT-X-STREAM-INF` variant of an HLS master playlist.
struct HLSVariantInfo: Sendable {
    var url: URL
    var bandwidth: Double
    var attributes: [String: String]
}

private struct HLSPreparedAudio {
    var rendition: HLSMediaRendition
    var playlist: HLSMediaPlaylist
    var folderName: String
}

private struct HLSPreparedSubtitle {
    var rendition: HLSMediaRendition
    var folderName: String
    var playlist: HLSMediaPlaylist?
    var rawData: Data?
    var rawExtension: String?
}

/// Thread-safe progress accumulator shared by the video, audio and subtitle playlists of one download.
private final class HLSProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: Double = 0
    private var total: Double = 0.001
    private var bytes: Int64 = 0

    func addTotal(_ value: Double) {
        lock.lock()
        total += max(0, value)
        lock.unlock()
    }

    func addCompleted(_ value: Double) {
        lock.lock()
        completed += max(0, value)
        lock.unlock()
    }

    func addBytes(_ value: Int64) {
        lock.lock()
        bytes += max(0, value)
        lock.unlock()
    }

    func snapshot() -> (fraction: Double, bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        let fraction = total > 0 ? min(0.999, completed / total) : 0
        return (fraction, bytes)
    }
}

/// Thread-safe cache of AES-128 keys shared across all media playlists of a stream.
private final class HLSKeyCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func cached(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func store(_ data: Data, for key: String) {
        lock.lock()
        storage[key] = data
        lock.unlock()
    }
}

/// Thread-safe pause/cancel flag shared between DownloadManager and an in-flight HLS download.
final class DownloadControl: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var cancelled = false

    func setPaused(_ value: Bool) {
        lock.lock()
        paused = value
        lock.unlock()
    }

    func setCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func waitIfPaused() async {
        while isPaused && !isCancelled && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

/// Downloads HLS streams (master + media playlists, separate audio/subtitle renditions, AES-128
/// encryption, fMP4 init maps) into a self-contained local folder with a rewritten master playlist.
struct HLSDownloader: Sendable {
    typealias ProgressHandler = @Sendable (Double, Int64, Int64) async -> Void

    func download(
        item: DownloadItem,
        to folder: URL,
        control: DownloadControl,
        progress: @escaping ProgressHandler
    ) async -> HLSDownloadResult {
        let headers = item.headers
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let initialURL = URL(string: item.remoteURL) else {
                return HLSDownloadResult(localPlaylist: nil, error: "URL HLS invalide.")
            }
            let playlistText = try await Self.fetchText(url: initialURL, headers: headers)
            let tracker = HLSProgressTracker()
            let keyCache = HLSKeyCache()

            if playlistText.contains("#EXT-X-STREAM-INF") {
                let localMaster = try await downloadMaster(
                    playlistText: playlistText,
                    baseURL: initialURL,
                    folder: folder,
                    headers: headers,
                    control: control,
                    tracker: tracker,
                    keyCache: keyCache,
                    progress: progress
                )
                let snapshot = tracker.snapshot()
                await progress(1.0, snapshot.bytes, 0)
                return HLSDownloadResult(localPlaylist: localMaster, error: nil)
            }

            let playlist = Self.parseMediaPlaylist(playlistText, baseURL: initialURL)
            if let feature = playlist.unsupportedFeature {
                return HLSDownloadResult(
                    localPlaylist: nil,
                    error: "Ce flux HLS utilise une fonctionnalité non prise en charge (\(feature)). Choisissez une autre qualité ou une autre source."
                )
            }
            guard !playlist.segments.isEmpty else {
                return HLSDownloadResult(localPlaylist: nil, error: "La playlist HLS ne contient aucun segment.")
            }
            tracker.addTotal(Self.workUnits(for: playlist))
            let localPlaylist = try await storeMediaPlaylist(
                playlist: playlist,
                folder: folder,
                headers: headers,
                control: control,
                tracker: tracker,
                keyCache: keyCache,
                progress: progress
            )
            let snapshot = tracker.snapshot()
            await progress(1.0, snapshot.bytes, 0)
            return HLSDownloadResult(localPlaylist: localPlaylist, error: nil)
        } catch is CancellationError {
            return HLSDownloadResult(localPlaylist: nil, error: nil, cancelled: true)
        } catch {
            if Task.isCancelled || control.isCancelled {
                return HLSDownloadResult(localPlaylist: nil, error: nil, cancelled: true)
            }
            return HLSDownloadResult(localPlaylist: nil, error: error.localizedDescription)
        }
    }

    // MARK: - Master playlists (variants + separate audio/subtitle renditions)

    private func downloadMaster(
        playlistText: String,
        baseURL: URL,
        folder: URL,
        headers: [String: String],
        control: DownloadControl,
        tracker: HLSProgressTracker,
        keyCache: HLSKeyCache,
        progress: @escaping ProgressHandler
    ) async throws -> URL {
        let variants = Self.parseVariants(from: playlistText, baseURL: baseURL)
        guard let selected = variants.max(by: { $0.bandwidth < $1.bandwidth }) ?? variants.first else {
            throw HLSError.message("Aucun flux HLS disponible dans le manifeste.")
        }
        let variantText = try await Self.fetchText(url: selected.url, headers: headers)
        let videoPlaylist = Self.parseMediaPlaylist(variantText, baseURL: selected.url)
        if let feature = videoPlaylist.unsupportedFeature {
            throw HLSError.message("Ce flux HLS utilise une fonctionnalité non prise en charge (\(feature)). Choisissez une autre qualité ou une autre source.")
        }
        guard !videoPlaylist.segments.isEmpty else {
            throw HLSError.message("La playlist HLS ne contient aucun segment.")
        }

        let medias = Self.parseMediaRenditions(from: playlistText, baseURL: baseURL)
        let audioGroup = selected.attributes["AUDIO"]
        let subtitleGroup = selected.attributes["SUBTITLES"]
        let audioRenditions: [HLSMediaRendition]
        if let audioGroup, !audioGroup.isEmpty {
            audioRenditions = medias.filter { $0.type == "AUDIO" && $0.url != nil && $0.groupId == audioGroup }
        } else {
            audioRenditions = []
        }
        let subtitleRenditions: [HLSMediaRendition]
        if let subtitleGroup, !subtitleGroup.isEmpty {
            subtitleRenditions = medias.filter { $0.type == "SUBTITLES" && $0.url != nil && $0.groupId == subtitleGroup }
        } else {
            subtitleRenditions = []
        }
        try Self.checkCancelled(control)

        var preparedAudio: [HLSPreparedAudio] = []
        for (index, rendition) in audioRenditions.enumerated() {
            guard let url = rendition.url else { continue }
            try Self.checkCancelled(control)
            let text = try await Self.fetchText(url: url, headers: headers)
            let playlist = Self.parseMediaPlaylist(text, baseURL: url)
            if let feature = playlist.unsupportedFeature {
                throw HLSError.message("Piste audio HLS non prise en charge (\(feature)).")
            }
            guard !playlist.segments.isEmpty else { continue }
            preparedAudio.append(HLSPreparedAudio(rendition: rendition, playlist: playlist, folderName: "audio_\(index)"))
        }

        var preparedSubtitles: [HLSPreparedSubtitle] = []
        for (index, rendition) in subtitleRenditions.enumerated() {
            guard let url = rendition.url else { continue }
            try Self.checkCancelled(control)
            let data = try await Self.fetchData(url: url, headers: headers)
            tracker.addBytes(Int64(data.count))
            let folderName = "subs_\(index)"
            let text = String(data: data, encoding: .utf8) ?? ""
            if text.contains("#EXTM3U") {
                let playlist = Self.parseMediaPlaylist(text, baseURL: url)
                if let feature = playlist.unsupportedFeature {
                    throw HLSError.message("Sous-titres HLS non pris en charge (\(feature)).")
                }
                if !playlist.segments.isEmpty {
                    preparedSubtitles.append(HLSPreparedSubtitle(rendition: rendition, folderName: folderName, playlist: playlist, rawData: nil, rawExtension: nil))
                    continue
                }
            }
            let ext = Self.localExtension(for: url, fallback: "vtt")
            let safeExtension = ["vtt", "webvtt", "srt", "ass"].contains(ext) ? ext : "vtt"
            preparedSubtitles.append(HLSPreparedSubtitle(rendition: rendition, folderName: folderName, playlist: nil, rawData: data, rawExtension: safeExtension))
        }

        let subtitleWork = preparedSubtitles.reduce(0.0) { partial, subtitle in
            partial + (subtitle.playlist.map { Self.workUnits(for: $0) } ?? 1.0)
        }
        tracker.addTotal(
            Self.workUnits(for: videoPlaylist)
                + preparedAudio.reduce(0.0) { $0 + Self.workUnits(for: $1.playlist) }
                + subtitleWork
        )

        let videoFolder = folder.appendingPathComponent("video", isDirectory: true)
        try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
        _ = try await storeMediaPlaylist(
            playlist: videoPlaylist,
            folder: videoFolder,
            headers: headers,
            control: control,
            tracker: tracker,
            keyCache: keyCache,
            progress: progress
        )

        var audioLines: [String] = []
        for audio in preparedAudio {
            let directory = folder.appendingPathComponent(audio.folderName, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = try await storeMediaPlaylist(
                playlist: audio.playlist,
                folder: directory,
                headers: headers,
                control: control,
                tracker: tracker,
                keyCache: keyCache,
                progress: progress
            )
            audioLines.append(Self.mediaLine(rendition: audio.rendition, localURI: "\(audio.folderName)/index.m3u8"))
        }

        var subtitleLines: [String] = []
        for subtitle in preparedSubtitles {
            let directory = folder.appendingPathComponent(subtitle.folderName, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let playlist = subtitle.playlist {
                _ = try await storeMediaPlaylist(
                    playlist: playlist,
                    folder: directory,
                    headers: headers,
                    control: control,
                    tracker: tracker,
                    keyCache: keyCache,
                    progress: progress
                )
                subtitleLines.append(Self.mediaLine(rendition: subtitle.rendition, localURI: "\(subtitle.folderName)/index.m3u8"))
            } else if let rawData = subtitle.rawData {
                let ext = subtitle.rawExtension ?? "vtt"
                let fileName = "subtitles.\(ext)"
                try rawData.write(to: directory.appendingPathComponent(fileName), options: .atomic)
                // Wrap the standalone subtitle file in a VOD media playlist so EXT-X-MEDIA always points to a playlist.
                let wrappedPlaylist: [String] = [
                    "#EXTM3U",
                    "#EXT-X-VERSION:3",
                    "#EXT-X-TARGETDURATION:86400",
                    "#EXT-X-MEDIA-SEQUENCE:0",
                    "#EXT-X-PLAYLIST-TYPE:VOD",
                    "#EXTINF:86400.000,",
                    fileName,
                    "#EXT-X-ENDLIST"
                ]
                try wrappedPlaylist.joined(separator: "\n").write(
                    to: directory.appendingPathComponent("index.m3u8"),
                    atomically: true,
                    encoding: .utf8
                )
                tracker.addCompleted(1.0)
                let snapshot = tracker.snapshot()
                await progress(snapshot.fraction, snapshot.bytes, 0)
                subtitleLines.append(Self.mediaLine(rendition: subtitle.rendition, localURI: "\(subtitle.folderName)/index.m3u8"))
            }
        }

        try Self.checkCancelled(control)

        var lines: [String] = ["#EXTM3U", "#EXT-X-VERSION:7"]
        lines.append(contentsOf: audioLines)
        lines.append(contentsOf: subtitleLines)
        var streamAttributes = "BANDWIDTH=\(Int(max(selected.bandwidth, 1)))"
        if let resolution = selected.attributes["RESOLUTION"], !resolution.isEmpty {
            streamAttributes += ",RESOLUTION=\(resolution)"
        }
        if let codecs = selected.attributes["CODECS"], !codecs.isEmpty {
            streamAttributes += ",CODECS=\"\(Self.quoted(codecs))\""
        }
        if let frameRate = selected.attributes["FRAME-RATE"], !frameRate.isEmpty {
            streamAttributes += ",FRAME-RATE=\(frameRate)"
        }
        if let audioGroup, !audioGroup.isEmpty, !preparedAudio.isEmpty {
            streamAttributes += ",AUDIO=\"\(Self.quoted(audioGroup))\""
        }
        if let subtitleGroup, !subtitleGroup.isEmpty, !preparedSubtitles.isEmpty {
            streamAttributes += ",SUBTITLES=\"\(Self.quoted(subtitleGroup))\""
        }
        lines.append("#EXT-X-STREAM-INF:\(streamAttributes)")
        lines.append("video/index.m3u8")
        let masterURL = folder.appendingPathComponent("index.m3u8")
        try lines.joined(separator: "\n").write(to: masterURL, atomically: true, encoding: .utf8)
        return masterURL
    }

    // MARK: - Media playlist storage

    private func storeMediaPlaylist(
        playlist: HLSMediaPlaylist,
        folder: URL,
        headers: [String: String],
        control: DownloadControl,
        tracker: HLSProgressTracker,
        keyCache: HLSKeyCache,
        progress: @escaping ProgressHandler
    ) async throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var mapFiles: [String: String] = [:]
        var segmentFiles: [String] = []
        var segmentDurations: [Double] = []
        var segmentMaps: [String?] = []
        var segmentDiscontinuities: [Bool] = []

        for (index, segment) in playlist.segments.enumerated() {
            try Self.checkCancelled(control)
            await control.waitIfPaused()
            try Self.checkCancelled(control)

            var mapFileName: String?
            if let mapURL = segment.map {
                if let existing = mapFiles[mapURL.absoluteString] {
                    mapFileName = existing
                } else {
                    let mapExt = Self.localExtension(for: mapURL, fallback: "mp4")
                    let fileName = "map_\(mapFiles.count).\(mapExt)"
                    let mapData = try await Self.fetchData(url: mapURL, headers: headers)
                    try mapData.write(to: folder.appendingPathComponent(fileName), options: .atomic)
                    mapFiles[mapURL.absoluteString] = fileName
                    mapFileName = fileName
                    tracker.addBytes(Int64(mapData.count))
                }
            }

            let extensionName = Self.segmentExtension(for: segment)
            let fileName = String(format: "seg_%05d.%@", index, extensionName)
            let fileURL = folder.appendingPathComponent(fileName)
            let existingSize = Self.fileSize(fileURL)
            if existingSize > 0 {
                tracker.addBytes(existingSize)
            } else {
                var data = try await Self.fetchData(url: segment.url, headers: headers, byteRange: segment.byteRange)
                if let key = segment.key {
                    let keyString = key.url.absoluteString
                    let keyData: Data
                    if let cached = keyCache.cached(keyString) {
                        keyData = cached
                    } else {
                        let fetched = try await Self.fetchData(url: key.url, headers: headers)
                        keyCache.store(fetched, for: keyString)
                        keyData = fetched
                    }
                    guard keyData.count == 16 else {
                        throw HLSError.message("Clé AES-128 invalide pour le segment \(index).")
                    }
                    let iv = key.iv ?? Self.iv(forSequence: segment.sequence)
                    guard let decrypted = Self.decryptAES128(data: data, key: keyData, iv: iv) else {
                        throw HLSError.message("Déchiffrement AES-128 impossible pour le segment \(index).")
                    }
                    data = decrypted
                }
                try data.write(to: fileURL, options: .atomic)
                tracker.addBytes(Int64(data.count))
            }

            segmentFiles.append(fileName)
            segmentDurations.append(segment.duration)
            segmentMaps.append(mapFileName)
            segmentDiscontinuities.append(segment.discontinuity)
            tracker.addCompleted(max(segment.duration, 0.001))
            let snapshot = tracker.snapshot()
            await progress(snapshot.fraction, snapshot.bytes, 0)
        }

        // Local VOD playlist pointing to the downloaded, decrypted segments in the same folder.
        let hasInitMap = segmentMaps.contains { $0 != nil }
        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:\(hasInitMap ? 7 : 3)",
            "#EXT-X-TARGETDURATION:\(max(1, Int(ceil(Double(playlist.targetDuration)))))",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD"
        ]
        var currentMap: String?
        for index in segmentFiles.indices {
            if segmentDiscontinuities.indices.contains(index), segmentDiscontinuities[index], index > 0 {
                lines.append("#EXT-X-DISCONTINUITY")
            }
            let mapForSegment = segmentMaps[index]
            if let mapForSegment, mapForSegment != currentMap {
                lines.append("#EXT-X-MAP:URI=\"\(mapForSegment)\"")
                currentMap = mapForSegment
            }
            lines.append(String(format: "#EXTINF:%.3f,", segmentDurations[index]))
            lines.append(segmentFiles[index])
        }
        lines.append("#EXT-X-ENDLIST")
        let playlistURL = folder.appendingPathComponent("index.m3u8")
        try lines.joined(separator: "\n").write(to: playlistURL, atomically: true, encoding: .utf8)
        return playlistURL
    }

    // MARK: - Networking

    static func fetchData(url: URL, headers: [String: String], byteRange: HLSByteRange? = nil) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 45)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        }
        if let byteRange {
            let end = byteRange.offset + byteRange.length - 1
            request.setValue("bytes=\(byteRange.offset)-\(end)", forHTTPHeaderField: "Range")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HLSError.message("Réseau : \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw HLSError.message("Réponse réseau invalide.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HLSError.message("HTTP \(http.statusCode) lors du téléchargement de \(url.lastPathComponent).")
        }
        if let byteRange, http.statusCode == 200, data.count >= Int(byteRange.offset + byteRange.length) {
            let start = Int(byteRange.offset)
            let end = start + Int(byteRange.length)
            return data.subdata(in: start..<end)
        }
        return data
    }

    static func fetchText(url: URL, headers: [String: String]) async throws -> String {
        let data = try await fetchData(url: url, headers: headers)
        guard let text = String(data: data, encoding: .utf8) else {
            throw HLSError.message("Contenu texte illisible.")
        }
        return text
    }

    // MARK: - Master playlist parsing

    static func parseVariants(from text: String, baseURL: URL) -> [HLSVariantInfo] {
        let lines = text.components(separatedBy: .newlines)
        var variants: [HLSVariantInfo] = []
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                let bandwidth = Double(attributes["BANDWIDTH"] ?? "")
                    ?? Double(attributes["AVERAGE-BANDWIDTH"] ?? "")
                    ?? 0
                var next = index + 1
                while next < lines.count {
                    let candidate = lines[next].trimmingCharacters(in: .whitespacesAndNewlines)
                    if candidate.isEmpty || candidate.hasPrefix("#") {
                        next += 1
                        continue
                    }
                    break
                }
                if next < lines.count,
                   let url = resolve(lines[next].trimmingCharacters(in: .whitespacesAndNewlines), base: baseURL) {
                    variants.append(HLSVariantInfo(url: url, bandwidth: bandwidth, attributes: attributes))
                }
            }
            index += 1
        }
        return variants
    }

    static func parseMediaRenditions(from text: String, baseURL: URL) -> [HLSMediaRendition] {
        var renditions: [HLSMediaRendition] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let attributes = parseAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            let type = (attributes["TYPE"] ?? "").uppercased()
            guard type == "AUDIO" || type == "SUBTITLES" else { continue }
            guard let group = attributes["GROUP-ID"], !group.isEmpty else { continue }
            let url = attributes["URI"].flatMap { resolve($0, base: baseURL) }
            renditions.append(HLSMediaRendition(
                type: type,
                groupId: group,
                name: attributes["NAME"] ?? type.capitalized,
                language: attributes["LANGUAGE"],
                isDefault: (attributes["DEFAULT"] ?? "").uppercased() == "YES",
                isAutoSelect: (attributes["AUTOSELECT"] ?? "").uppercased() == "YES",
                isForced: (attributes["FORCED"] ?? "").uppercased() == "YES",
                channels: attributes["CHANNELS"],
                url: url
            ))
        }
        return renditions
    }

    static func mediaLine(rendition: HLSMediaRendition, localURI: String) -> String {
        var parts: [String] = [
            "TYPE=\(rendition.type)",
            "GROUP-ID=\"\(quoted(rendition.groupId))\"",
            "NAME=\"\(quoted(rendition.name))\"",
            "URI=\"\(localURI)\""
        ]
        if let language = rendition.language, !language.isEmpty {
            parts.append("LANGUAGE=\"\(quoted(language))\"")
        }
        if rendition.isDefault {
            parts.append("DEFAULT=YES")
        }
        if rendition.isAutoSelect {
            parts.append("AUTOSELECT=YES")
        }
        if rendition.isForced {
            parts.append("FORCED=YES")
        }
        if let channels = rendition.channels, !channels.isEmpty {
            parts.append("CHANNELS=\"\(quoted(channels))\"")
        }
        return "#EXT-X-MEDIA:" + parts.joined(separator: ",")
    }

    static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'")
    }

    // MARK: - Playlist parsing

    static func resolve(_ uri: String, base: URL) -> URL? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), let scheme = absolute.scheme, !scheme.isEmpty {
            return absolute
        }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    static func parseAttributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
            } else if character == "," && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { parts.append(current) }
        for part in parts {
            guard let equalIndex = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<equalIndex]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            var value = String(part[part.index(after: equalIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    /// Kept for diagnostics: reports whether a master playlist routes audio through a separate
    /// `EXT-X-MEDIA` rendition. Such streams are now downloaded with their audio renditions.
    static func hasSeparateAudioRendition(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        var audioGroupsWithURI = Set<String>()
        var referencedGroups = Set<String>()
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
                if (attributes["TYPE"] ?? "").uppercased() == "AUDIO",
                   attributes["URI"] != nil,
                   let group = attributes["GROUP-ID"], !group.isEmpty {
                    audioGroupsWithURI.insert(group)
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                if let group = attributes["AUDIO"], !group.isEmpty {
                    referencedGroups.insert(group)
                }
            }
        }
        return !audioGroupsWithURI.isDisjoint(with: referencedGroups)
    }

    static func selectVariant(from text: String, baseURL: URL) -> URL? {
        let variants = parseVariants(from: text, baseURL: baseURL)
        return (variants.max(by: { $0.bandwidth < $1.bandwidth }) ?? variants.first)?.url
    }

    static func parseMediaPlaylist(_ text: String, baseURL: URL) -> HLSMediaPlaylist {
        let lines = text.components(separatedBy: .newlines)
        var segments: [HLSSegment] = []
        var mediaSequence = 0
        var targetDuration = 6
        var endList = false
        var currentKey: HLSKey?
        var currentMap: URL?
        var pendingDuration: Double?
        var pendingByteRange: String?
        var pendingDiscontinuity = false
        var unsupportedFeature: String?
        var nextByteOffset: Int64 = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                let value = String(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count))
                mediaSequence = Int(value.trimmingCharacters(in: .whitespaces)) ?? 0
                continue
            }
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                let value = String(line.dropFirst("#EXT-X-TARGETDURATION:".count))
                targetDuration = max(1, Int(value.trimmingCharacters(in: .whitespaces)) ?? 6)
                continue
            }
            if line.hasPrefix("#EXT-X-ENDLIST") {
                endList = true
                continue
            }
            if line.hasPrefix("#EXT-X-KEY:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                let method = (attributes["METHOD"] ?? "NONE").uppercased()
                if method == "NONE" {
                    currentKey = nil
                } else if method == "AES-128", let uri = attributes["URI"], let keyURL = resolve(uri, base: baseURL) {
                    let iv = attributes["IV"].flatMap { parseIV($0) }
                    currentKey = HLSKey(url: keyURL, iv: iv)
                } else {
                    currentKey = nil
                    unsupportedFeature = unsupportedFeature ?? "chiffrement \(method)"
                }
                continue
            }
            if line.hasPrefix("#EXT-X-MAP:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let byteRange = attributes["BYTERANGE"], !byteRange.isEmpty {
                    unsupportedFeature = unsupportedFeature ?? "EXT-X-MAP avec BYTERANGE"
                }
                if let uri = attributes["URI"], let mapURL = resolve(uri, base: baseURL) {
                    currentMap = mapURL
                }
                continue
            }
            if line.hasPrefix("#EXT-X-DISCONTINUITY"), !line.hasPrefix("#EXT-X-DISCONTINUITY-SEQUENCE") {
                pendingDiscontinuity = true
                continue
            }
            if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingByteRange = String(line.dropFirst("#EXT-X-BYTERANGE:".count)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",", maxSplits: 1).first.map { String($0) } ?? ""
                pendingDuration = Double(value.trimmingCharacters(in: .whitespaces)) ?? 0
                continue
            }
            if line.hasPrefix("#") { continue }

            guard let url = resolve(line, base: baseURL) else { continue }
            var byteRange: HLSByteRange?
            if let pending = pendingByteRange {
                let parts = pending.split(separator: "@", maxSplits: 1).map { String($0) }
                let length = Int64(parts.first ?? "") ?? 0
                if length > 0 {
                    let offset: Int64
                    if parts.count > 1 {
                        offset = Int64(parts[1]) ?? 0
                    } else {
                        offset = nextByteOffset
                    }
                    byteRange = HLSByteRange(offset: offset, length: length)
                    nextByteOffset = offset + length
                }
            }
            segments.append(HLSSegment(
                url: url,
                duration: pendingDuration ?? 0,
                sequence: mediaSequence + segments.count,
                key: currentKey,
                map: currentMap,
                byteRange: byteRange,
                discontinuity: pendingDiscontinuity && !segments.isEmpty
            ))
            pendingDuration = nil
            pendingByteRange = nil
            pendingDiscontinuity = false
        }
        return HLSMediaPlaylist(
            segments: segments,
            targetDuration: targetDuration,
            endList: endList,
            unsupportedFeature: unsupportedFeature
        )
    }

    // MARK: - Helpers

    private static func workUnits(for playlist: HLSMediaPlaylist) -> Double {
        max(0.001, playlist.segments.reduce(0.0) { $0 + max($1.duration, 0.001) })
    }

    private static func segmentExtension(for segment: HLSSegment) -> String {
        let urlExtension = segment.url.pathExtension.lowercased()
        if ["ts", "m4s", "mp4", "aac", "vtt", "webvtt", "srt", "ass"].contains(urlExtension) {
            return urlExtension
        }
        return segment.map != nil ? "m4s" : "ts"
    }

    private static func checkCancelled(_ control: DownloadControl) throws {
        if Task.isCancelled || control.isCancelled {
            throw CancellationError()
        }
    }

    // MARK: - Crypto helpers

    static func parseIV(_ raw: String) -> Data? {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hex.hasPrefix("0x") { hex = String(hex.dropFirst(2)) }
        guard !hex.isEmpty, hex.count <= 32 else { return nil }
        if hex.count % 2 == 1 { hex = "0" + hex }
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        if data.count < 16 {
            data = Data(repeating: 0, count: 16 - data.count) + data
        }
        return data.count == 16 ? data : nil
    }

    static func iv(forSequence sequence: Int) -> Data {
        var value = UInt64(max(0, sequence))
        var bytes = [UInt8](repeating: 0, count: 16)
        var offset = 15
        while offset >= 8 {
            bytes[offset] = UInt8(value & 0xFF)
            value >>= 8
            offset -= 1
        }
        return Data(bytes)
    }

    static func decryptAES128(data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == 16, iv.count == 16, !data.isEmpty else { return nil }
        let bufferSize = data.count + kCCBlockSizeAES128
        var output = Data(count: bufferSize)
        var outputLength = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress,
                            data.count,
                            outputBytes.baseAddress,
                            bufferSize,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(outputLength))
    }

    static func localExtension(for url: URL, fallback: String) -> String {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, ext.count <= 5, ext.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return ext
        }
        return fallback
    }

    static func fileSize(_ url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return 0 }
        return Int64(size)
    }
}
