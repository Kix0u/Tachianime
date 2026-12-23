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

/// Downloads HLS streams (master + media playlists, AES-128 encryption, fMP4 init maps) into a local playlist.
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
            var mediaText = playlistText
            var mediaBase = initialURL
            if playlistText.contains("#EXT-X-STREAM-INF") {
                if Self.hasSeparateAudioRendition(playlistText) {
                    return HLSDownloadResult(
                        localPlaylist: nil,
                        error: "Ce flux HLS diffuse l'audio dans une piste séparée, non prise en charge par le téléchargement hors-ligne. Choisissez une autre qualité ou une autre source."
                    )
                }
                guard let variant = Self.selectVariant(from: playlistText, baseURL: initialURL) else {
                    return HLSDownloadResult(localPlaylist: nil, error: "Aucun flux HLS disponible dans le manifeste.")
                }
                mediaText = try await Self.fetchText(url: variant, headers: headers)
                mediaBase = variant
            }

            let playlist = Self.parseMediaPlaylist(mediaText, baseURL: mediaBase)
            if let feature = playlist.unsupportedFeature {
                return HLSDownloadResult(
                    localPlaylist: nil,
                    error: "Ce flux HLS utilise une fonctionnalité non prise en charge (\(feature)). Choisissez une autre qualité ou une autre source."
                )
            }
            guard !playlist.segments.isEmpty else {
                return HLSDownloadResult(localPlaylist: nil, error: "La playlist HLS ne contient aucun segment.")
            }

            var keyCache: [String: Data] = [:]
            var mapFiles: [String: String] = [:]
            var segmentFiles: [String] = []
            var segmentDurations: [Double] = []
            var segmentMaps: [String?] = []
            var segmentDiscontinuities: [Bool] = []
            var bytesReceived: Int64 = 0
            let totalDuration = max(playlist.segments.reduce(0) { $0 + max($1.duration, 0.001) }, 0.001)
            var completedDuration: Double = 0

            for (index, segment) in playlist.segments.enumerated() {
                if Task.isCancelled || control.isCancelled {
                    return HLSDownloadResult(localPlaylist: nil, error: nil, cancelled: true)
                }
                await control.waitIfPaused()
                if Task.isCancelled || control.isCancelled {
                    return HLSDownloadResult(localPlaylist: nil, error: nil, cancelled: true)
                }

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
                        bytesReceived += Int64(mapData.count)
                    }
                }

                let extensionName = segment.map != nil ? "m4s" : "ts"
                let fileName = String(format: "seg_%05d.%@", index, extensionName)
                let fileURL = folder.appendingPathComponent(fileName)
                let existingSize = Self.fileSize(fileURL)
                if existingSize > 0 {
                    bytesReceived += existingSize
                } else {
                    var data = try await Self.fetchData(url: segment.url, headers: headers, byteRange: segment.byteRange)
                    if let key = segment.key {
                        let keyString = key.url.absoluteString
                        let keyData: Data
                        if let cached = keyCache[keyString] {
                            keyData = cached
                        } else {
                            let fetched = try await Self.fetchData(url: key.url, headers: headers)
                            keyCache[keyString] = fetched
                            keyData = fetched
                        }
                        guard keyData.count == 16 else {
                            return HLSDownloadResult(localPlaylist: nil, error: "Clé AES-128 invalide pour le segment \(index).")
                        }
                        let iv = key.iv ?? Self.iv(forSequence: segment.sequence)
                        guard let decrypted = Self.decryptAES128(data: data, key: keyData, iv: iv) else {
                            return HLSDownloadResult(localPlaylist: nil, error: "Déchiffrement AES-128 impossible pour le segment \(index).")
                        }
                        data = decrypted
                    }
                    try data.write(to: fileURL, options: .atomic)
                    bytesReceived += Int64(data.count)
                }

                segmentFiles.append(fileName)
                segmentDurations.append(segment.duration)
                segmentMaps.append(mapFileName)
                segmentDiscontinuities.append(segment.discontinuity)
                completedDuration += max(segment.duration, 0.001)
                let fraction = min(0.999, completedDuration / totalDuration)
                await progress(fraction, bytesReceived, 0)
            }

            // Local VOD playlist pointing to the downloaded, decrypted segments.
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
            await progress(1.0, bytesReceived, 0)
            return HLSDownloadResult(localPlaylist: playlistURL, error: nil)
        } catch {
            if Task.isCancelled || control.isCancelled {
                return HLSDownloadResult(localPlaylist: nil, error: nil, cancelled: true)
            }
            return HLSDownloadResult(localPlaylist: nil, error: error.localizedDescription)
        }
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

    /// Returns true when the master playlist routes audio through a separate `EXT-X-MEDIA` rendition,
    /// which cannot be stored as a single self-contained offline stream by the segment downloader.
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
        let lines = text.components(separatedBy: .newlines)
        var bestBandwidth: Double = -1
        var bestURL: URL?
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
                   let url = resolve(lines[next].trimmingCharacters(in: .whitespacesAndNewlines), base: baseURL),
                   bandwidth >= bestBandwidth {
                    bestBandwidth = bandwidth
                    bestURL = url
                }
            }
            index += 1
        }
        return bestURL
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
