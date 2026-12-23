import Foundation
import Network

#if canImport(LibTorrent)
@preconcurrency import LibTorrent
#endif

// MARK: - Errors

private enum TorrentStreamError: LocalizedError {
    case unavailable
    case invalidSource
    case invalidTorrent
    case addFailed
    case metadataTimeout
    case fileMissing
    case serverUnavailable
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Le moteur torrent natif n'est pas disponible dans cette compilation."
        case .invalidSource:
            return "Le lien torrent ou magnet est invalide."
        case .invalidTorrent:
            return "Le fichier .torrent n'a pas pu être lu."
        case .addFailed:
            return "Le torrent n'a pas pu être ajouté au moteur."
        case .metadataTimeout:
            return "Les métadonnées du torrent n'ont pas été reçues à temps."
        case .fileMissing:
            return "Aucun fichier vidéo n'a été trouvé dans le torrent."
        case .serverUnavailable:
            return "Le serveur local de lecture n'a pas pu démarrer."
        case let .downloadFailed(reason):
            return "Téléchargement torrent impossible : \(reason)"
        }
    }
}

// MARK: - Local HTTP file server

/// Serves a growing torrent file over loopback HTTP with Range support so KSPlayer can start
/// playing as soon as the first sequential pieces are written to disk.
private final class TorrentStreamHTTPServer: @unchecked Sendable {
    private let fileURL: URL
    private let expectedSize: Int64
    private let token: String
    private let queue = DispatchQueue(label: "app.tachianime.torrent-stream.server", qos: .userInitiated)

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false

    init(fileURL: URL, expectedSize: Int64, token: String) {
        self.fileURL = fileURL
        self.expectedSize = max(0, expectedSize)
        self.token = token
    }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            self.queue.async {
                self.connections[ObjectIdentifier(connection)] = connection
            }
            connection.start(queue: self.queue)
            Task { [weak self] in
                await self?.serve(connection)
            }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    guard let rawPort = listener.port?.rawValue, rawPort != 0 else {
                        continuation.resume(throwing: TorrentStreamError.serverUnavailable)
                        return
                    }
                    continuation.resume(returning: rawPort)
                case let .failed(error):
                    resumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: TorrentStreamError.serverUnavailable)
                default:
                    break
                }
            }
            listener.start(queue: self.queue)
        }
        return port
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values {
                connection.cancel()
            }
            self.connections.removeAll()
        }
    }

    // MARK: Connections

    private func serve(_ connection: NWConnection) async {
        defer {
            connection.cancel()
            queue.async { [weak self] in
                self?.connections.removeValue(forKey: ObjectIdentifier(connection))
            }
        }
        do {
            let request = try await readRequest(connection)
            guard !request.isEmpty else { return }
            try await respond(to: request, on: connection)
        } catch {
            return
        }
    }

    private func readRequest(_ connection: NWConnection) async throws -> String {
        var buffer = Data()
        while buffer.count < 65_536 {
            let (chunk, isComplete) = try await receiveChunk(connection)
            if let chunk {
                buffer.append(chunk)
            }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                return String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
            }
            if isComplete {
                break
            }
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    private func receiveChunk(_ connection: NWConnection) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data, isComplete))
                }
            }
        }
    }

    private func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    // MARK: Request handling

    private func respond(to request: String, on connection: NWConnection) async throws {
        let lines = request.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return }
        let method = parts[0].uppercased()
        let target = parts[1]
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        guard path == "/stream/\(token)" || path.hasSuffix("/stream/\(token)") else {
            try await sendPlain(status: "404 Not Found", message: "Not Found", on: connection)
            return
        }
        guard method == "GET" || method == "HEAD" else {
            try await sendPlain(status: "405 Method Not Allowed", message: "Method Not Allowed", on: connection)
            return
        }

        let diskSize = fileSizeOnDisk()
        let total = expectedSize > 0 ? expectedSize : diskSize
        guard total > 0 else {
            try await sendPlain(status: "503 Service Unavailable", message: "Stream not ready", on: connection)
            return
        }

        var start: Int64 = 0
        var end: Int64 = total - 1
        let rangeHeader = lines.first(where: { $0.lowercased().hasPrefix("range:") }).map {
            String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        if let rangeHeader,
           let rangeValue = rangeHeader.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true).last.map(String.init) {
            let bounds = rangeValue.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if bounds.count == 2 {
                if bounds[0].isEmpty {
                    // Suffix byte range: bytes=-N
                    if let suffix = Int64(bounds[1].trimmingCharacters(in: .whitespaces)), suffix > 0 {
                        start = max(0, total - suffix)
                        end = total - 1
                    }
                } else {
                    if let parsedStart = Int64(bounds[0].trimmingCharacters(in: .whitespaces)) {
                        start = parsedStart
                    }
                    if !bounds[1].isEmpty, let parsedEnd = Int64(bounds[1].trimmingCharacters(in: .whitespaces)) {
                        end = parsedEnd
                    }
                }
            } else if bounds.count == 1, let single = Int64(bounds[0].trimmingCharacters(in: .whitespaces)) {
                start = single
                end = total - 1
            }
        }

        guard start >= 0, start < total else {
            let header = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(total)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            try await send(Data(header.utf8), on: connection)
            return
        }
        end = min(max(end, start), total - 1)
        let length = end - start + 1
        let isPartial = rangeHeader != nil

        var headers = "HTTP/1.1 \(isPartial ? "206 Partial Content" : "200 OK")\r\n"
        headers += "Content-Type: \(mimeType)\r\n"
        headers += "Accept-Ranges: bytes\r\n"
        headers += "Content-Length: \(length)\r\n"
        if isPartial {
            headers += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
        }
        headers += "Cache-Control: no-store\r\n"
        headers += "Connection: close\r\n\r\n"
        try await send(Data(headers.utf8), on: connection)

        guard method == "GET", length > 0 else { return }
        // The torrent client creates the destination file lazily once the first pieces are
        // written. Wait briefly for it so the announced Content-Length is honoured instead of
        // closing the connection without a body.
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            var waited = 0.0
            while !FileManager.default.fileExists(atPath: fileURL.path) {
                if Task.isCancelled || queue.sync(execute: { self.stopped }) { return }
                try await Task.sleep(nanoseconds: 120_000_000)
                waited += 0.12
                if waited > 30 { return }
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }

        var offset = UInt64(start)
        var remaining = length
        var stalledSeconds = 0.0
        while remaining > 0 {
            if Task.isCancelled { return }
            let isStopped = queue.sync { self.stopped }
            if isStopped { return }
            let available = fileSizeOnDisk()
            if Int64(offset) >= available {
                // Sequential pieces are still being written: wait for the file to grow.
                try await Task.sleep(nanoseconds: 120_000_000)
                stalledSeconds += 0.12
                if stalledSeconds > 90 { return }
                continue
            }
            let chunkSize = Int(min(remaining, 256 * 1024, max(1, available - Int64(offset))))
            do {
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
                    try await Task.sleep(nanoseconds: 120_000_000)
                    stalledSeconds += 0.12
                    if stalledSeconds > 90 { return }
                    continue
                }
                try await send(data, on: connection)
                offset += UInt64(data.count)
                remaining -= Int64(data.count)
                stalledSeconds = 0
            } catch {
                return
            }
        }
    }

    private func sendPlain(status: String, message: String, on connection: NWConnection) async throws {
        let body = Data(message.utf8)
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: text/plain; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        try await send(Data(header.utf8), on: connection)
        try await send(body, on: connection)
    }

    private func fileSizeOnDisk() -> Int64 {
        if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
            return max(0, Int64(size))
        }
        return 0
    }

    private var mimeType: String {
        switch fileURL.pathExtension.lowercased() {
        case "mp4", "m4v":
            return "video/mp4"
        case "mkv":
            return "video/x-matroska"
        case "webm":
            return "video/webm"
        case "mov":
            return "video/quicktime"
        case "ts":
            return "video/mp2t"
        default:
            return "application/octet-stream"
        }
    }
}

// MARK: - Torrent stream service

#if canImport(LibTorrent)

/// Native torrent engine backed by XITRIX SwiftyTorrent (LibTorrentSPM): sequential piece
/// priorities for instant local streaming and full downloads for offline playback.
@MainActor
final class TorrentStreamService: NSObject, ObservableObject {
    private static let videoExtensions: Set<String> = ["mp4", "mkv", "webm", "mov", "m4v", "ts", "avi"]

    private struct StreamRecord {
        let sourceURL: String
        let token: String
        let server: TorrentStreamHTTPServer
        let handle: TorrentHandle
        let session: Session
        let fileURL: URL
        let streamURL: URL
    }

    private var session: Session?
    private var downloadRoot: URL?
    private var streams: [String: StreamRecord] = [:]
    private var completedLocalURLs: [String: URL] = [:]
    private var cancelledSources: Set<String> = []
    private var activeDownloadSources: Set<String> = []

    override init() {
        super.init()
    }

    // MARK: Detection

    nonisolated static func isTorrentURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("magnet:") { return true }
        if lower.hasPrefix("torrent:") { return true }
        if let url = URL(string: trimmed), url.pathExtension.lowercased() == "torrent" {
            return true
        }
        return lower.contains(".torrent?") || lower.hasSuffix(".torrent")
    }

    nonisolated static func isTorrentSource(_ source: VideoSource) -> Bool {
        let type = (source.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if type == "torrent" || type == "magnet" {
            return true
        }
        return isTorrentURL(source.url)
    }

    // MARK: Streaming

    /// Adds the torrent, selects the largest video file with sequential top priority and
    /// returns a loopback HTTP URL that KSPlayer can play immediately.
    func streamURL(for source: VideoSource) async throws -> URL {
        let raw = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw TorrentStreamError.invalidSource }
        if let url = source.resolvedURL, url.isFileURL {
            return url
        }
        if let cached = completedLocalURLs[raw], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        cancelledSources.remove(raw)

        if let existing = streams[raw] {
            existing.handle.updateSnapshot()
            let snapshot = existing.handle.snapshot
            if snapshot.isFinished, FileManager.default.fileExists(atPath: existing.fileURL.path) {
                existing.server.stop()
                streams.removeValue(forKey: raw)
                completedLocalURLs[raw] = existing.fileURL
                return existing.fileURL
            }
            return existing.streamURL
        }

        let (activeSession, root) = sessionAndRoots()
        let handle = try await addTorrent(for: source, key: raw, in: activeSession)
        var startedServer: TorrentStreamHTTPServer?
        do {
            let snapshot = try await waitForMetadata(handle: handle, key: raw, timeout: 60)
            guard let selected = pickVideoFile(from: snapshot) else {
                throw TorrentStreamError.fileMissing
            }
            applySelection(selected: selected, snapshot: snapshot, handle: handle)
            let fileURL = localURL(for: selected, snapshot: snapshot, downloadRoot: root)
            let token = Self.makeToken()
            let server = TorrentStreamHTTPServer(
                fileURL: fileURL,
                expectedSize: Int64(clamping: selected.size),
                token: token
            )
            startedServer = server
            let port = try await server.start()
            guard let streamURL = URL(string: "http://127.0.0.1:\(port)/stream/\(token)") else {
                throw TorrentStreamError.serverUnavailable
            }
            let record = StreamRecord(
                sourceURL: raw,
                token: token,
                server: server,
                handle: handle,
                session: activeSession,
                fileURL: fileURL,
                streamURL: streamURL
            )
            streams[raw] = record
            return streamURL
        } catch {
            startedServer?.stop()
            activeSession.removeTorrent(handle, deleteFiles: true)
            throw error
        }
    }

    // MARK: Offline download

    /// Downloads the selected video file fully and copies it into `destination`.
    func download(source: VideoSource, to destination: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let raw = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw TorrentStreamError.invalidSource }
        if let cached = completedLocalURLs[raw], FileManager.default.fileExists(atPath: cached.path) {
            progress(1.0)
            return cached
        }
        if let localURL = source.resolvedURL, localURL.isFileURL {
            guard FileManager.default.fileExists(atPath: localURL.path) else {
                throw TorrentStreamError.invalidSource
            }
            let name = localURL.lastPathComponent.isEmpty ? "video.mp4" : localURL.lastPathComponent
            let copied = try await Self.copyOrMove(from: localURL, to: destination, preferredName: name)
            completedLocalURLs[raw] = copied
            progress(1.0)
            return copied
        }

        cancelledSources.remove(raw)
        activeDownloadSources.insert(raw)
        defer { activeDownloadSources.remove(raw) }

        let (activeSession, root) = sessionAndRoots()
        let handle = try await addTorrent(for: source, key: raw, in: activeSession)
        var finished = false
        defer {
            if !finished {
                activeSession.removeTorrent(handle, deleteFiles: true)
            }
        }

        let snapshot = try await waitForMetadata(handle: handle, key: raw, timeout: 60)
        guard let selected = pickVideoFile(from: snapshot) else {
            throw TorrentStreamError.fileMissing
        }
        applySelection(selected: selected, snapshot: snapshot, handle: handle)
        let selectedIndex = selected.index
        let sourceFile = localURL(for: selected, snapshot: snapshot, downloadRoot: root)
        var lastReported = -1.0

        while true {
            if Task.isCancelled || cancelledSources.contains(raw) {
                throw CancellationError()
            }
            handle.updateSnapshot()
            let current = handle.snapshot
            let fraction = progressFraction(for: current, selectedIndex: selectedIndex)
            if fraction - lastReported >= 0.01 || fraction >= 1.0 {
                lastReported = fraction
                progress(fraction)
            }
            let fileDone: Bool = {
                if current.isFinished { return true }
                if let file = current.files.first(where: { $0.index == selectedIndex }) {
                    return file.size > 0 && file.downloaded >= file.size
                }
                return false
            }()
            if fileDone {
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        guard FileManager.default.fileExists(atPath: sourceFile.path) else {
            throw TorrentStreamError.fileMissing
        }
        let ext = (selected.path as NSString).pathExtension.lowercased()
        let fileName = Self.sanitizedFileName(selected.name, fallbackExtension: ext)
        let target = try await Self.copyOrMove(from: sourceFile, to: destination, preferredName: fileName)
        finished = true
        activeSession.removeTorrent(handle, deleteFiles: true)
        completedLocalURLs[raw] = target
        progress(1.0)
        return target
    }

    // MARK: Cancel

    func cancel(sourceURL: String) {
        let key = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelledSources.insert(key)
        if let record = streams.removeValue(forKey: key) {
            record.server.stop()
            record.session.removeTorrent(record.handle, deleteFiles: true)
        }
    }

    func stopAll() {
        for (key, record) in streams {
            cancelledSources.insert(key)
            record.server.stop()
            record.session.removeTorrent(record.handle, deleteFiles: true)
        }
        streams.removeAll()
        for key in activeDownloadSources {
            cancelledSources.insert(key)
        }
        if let session {
            for handle in session.torrents {
                session.removeTorrent(handle, deleteFiles: true)
            }
        }
    }

    // MARK: LibTorrent helpers

    private func sessionAndRoots() -> (Session, URL) {
        if let session, let downloadRoot {
            return (session, downloadRoot)
        }
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let root = base
            .appendingPathComponent("Tachianime", isDirectory: true)
            .appendingPathComponent("TorrentEngine", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let torrents = root.appendingPathComponent("Torrents", isDirectory: true)
        let fastResume = root.appendingPathComponent("FastResume", isDirectory: true)
        for directory in [downloads, torrents, fastResume] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let settings = Session.Settings()
        settings.preallocateStorage = false
        settings.maxActiveTorrents = 4
        settings.maxDownloadingTorrents = 4
        settings.maxUploadingTorrents = 1
        settings.isDhtEnabled = true
        settings.isLsdEnabled = true
        settings.isUtpEnabled = true
        settings.isUpnpEnabled = true
        settings.isNatEnabled = true

        let newSession = Session(
            downloads.path,
            torrentsPath: torrents.path,
            fastResumePath: fastResume.path,
            settings: settings
        )
        self.session = newSession
        self.downloadRoot = downloads
        return (newSession, downloads)
    }

    private func addTorrent(for source: VideoSource, key: String, in session: Session) async throws -> TorrentHandle {
        let raw = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let downloadable: Downloadable
        if raw.lowercased().hasPrefix("magnet:") || raw.lowercased().hasPrefix("torrent:") {
            let normalized = raw.lowercased().hasPrefix("torrent:") ? String(raw.dropFirst("torrent:".count)) : raw
            let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
            var url = URL(string: trimmed)
            if url == nil, let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                url = URL(string: escaped)
            }
            guard let magnetURL = url, let magnet = MagnetURI(with: magnetURL) else {
                throw TorrentStreamError.invalidSource
            }
            downloadable = magnet
        } else {
            guard let remoteURL = source.resolvedURL ?? URL(string: raw) else {
                throw TorrentStreamError.invalidSource
            }
            let data: Data
            if remoteURL.isFileURL {
                guard let localData = try? Data(contentsOf: remoteURL), !localData.isEmpty else {
                    throw TorrentStreamError.invalidTorrent
                }
                data = localData
            } else {
                var request = URLRequest(url: remoteURL, timeoutInterval: 30)
                for (name, value) in source.headers {
                    request.setValue(value, forHTTPHeaderField: name)
                }
                if !source.headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
                    request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
                }
                let fetched: Data
                let response: URLResponse
                do {
                    (fetched, response) = try await URLSession.shared.data(for: request)
                } catch let error as URLError where error.code == .cancelled {
                    throw CancellationError()
                }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw TorrentStreamError.downloadFailed("HTTP \(http.statusCode)")
                }
                data = fetched
            }
            guard !data.isEmpty, let torrent = TorrentFile(with: data) else {
                throw TorrentStreamError.invalidTorrent
            }
            downloadable = torrent
        }

        let before = Set(session.torrents.map { ObjectIdentifier($0) })
        let added = session.addTorrent(downloadable)
        var handle: TorrentHandle?
        for _ in 0..<24 {
            if Task.isCancelled || cancelledSources.contains(key) {
                throw CancellationError()
            }
            if let fresh = session.torrents.first(where: { !before.contains(ObjectIdentifier($0)) }) {
                handle = fresh
                break
            }
            if !added, session.torrents.count == before.count, let last = session.torrents.last {
                handle = last
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        guard let handle else {
            throw TorrentStreamError.addFailed
        }
        handle.setSequentialDownload(true)
        return handle
    }

    private func waitForMetadata(handle: TorrentHandle, key: String, timeout: TimeInterval) async throws -> TorrentHandle.Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled || cancelledSources.contains(key) {
                throw CancellationError()
            }
            handle.updateSnapshot()
            let snapshot = handle.snapshot
            if snapshot.hasMetadata, !snapshot.files.isEmpty {
                return snapshot
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        throw TorrentStreamError.metadataTimeout
    }

    private func pickVideoFile(from snapshot: TorrentHandle.Snapshot) -> FileEntry? {
        let files = snapshot.files.filter { !$0.isPrototype && $0.size > 0 }
        guard !files.isEmpty else { return nil }
        let videos = files.filter { file in
            let ext = (file.path as NSString).pathExtension.lowercased()
            return Self.videoExtensions.contains(ext)
        }
        if let best = videos.max(by: { $0.size < $1.size }) {
            return best
        }
        return files.max(by: { $0.size < $1.size })
    }

    private func applySelection(selected: FileEntry, snapshot: TorrentHandle.Snapshot, handle: TorrentHandle) {
        let topPriority = FileEntry.Priority(rawValue: 7)
        let noPriority = FileEntry.Priority(rawValue: 0)
        handle.setSequentialDownload(true)
        for file in snapshot.files where !file.isPrototype {
            if file.index == selected.index {
                if let topPriority {
                    handle.setFilePriority(topPriority, at: Int(file.index))
                }
            } else if let noPriority {
                handle.setFilePriority(noPriority, at: Int(file.index))
            }
        }
        handle.resume()
    }

    private func localURL(for file: FileEntry, snapshot: TorrentHandle.Snapshot, downloadRoot: URL) -> URL {
        let relativePath = file.path
        if relativePath.hasPrefix("/") {
            return URL(fileURLWithPath: relativePath)
        }
        let base: URL
        if let path = snapshot.downloadPath, !path.isEmpty {
            base = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            base = downloadRoot
        }
        return base.appendingPathComponent(relativePath)
    }

    private func progressFraction(for snapshot: TorrentHandle.Snapshot, selectedIndex: Int32) -> Double {
        if let file = snapshot.files.first(where: { $0.index == selectedIndex }), file.size > 0 {
            return min(max(Double(file.downloaded) / Double(file.size), 0), 1)
        }
        if snapshot.totalWanted > 0 {
            return min(max(Double(snapshot.totalWantedDone) / Double(snapshot.totalWanted), 0), 1)
        }
        return min(max(snapshot.progress, 0), 1)
    }

    // MARK: Utilities

    nonisolated private static func makeToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    nonisolated private static func sanitizedFileName(_ raw: String, fallbackExtension: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let fallback = fallbackExtension.isEmpty ? "mp4" : fallbackExtension
        if name.isEmpty || name == "." || name == ".." {
            return "video.\(fallback)"
        }
        if (name as NSString).pathExtension.isEmpty {
            name += ".\(fallback)"
        }
        return name
    }

    nonisolated private static func copyOrMove(from source: URL, to destination: URL, preferredName: String) async throws -> URL {
        try await Task.detached(priority: .utility) { () -> URL in
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            let name = preferredName.isEmpty ? "video.mp4" : preferredName
            let target = destination.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
            do {
                try fileManager.moveItem(at: source, to: target)
            } catch {
                try fileManager.copyItem(at: source, to: target)
            }
            return target
        }.value
    }
}

#else

/// Fallback implementation used when the SwiftyTorrent binary module is not linked.
@MainActor
final class TorrentStreamFallbackService: NSObject, ObservableObject {
    nonisolated static func isTorrentURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("magnet:") || lower.hasPrefix("torrent:") {
            return true
        }
        if let url = URL(string: trimmed), url.pathExtension.lowercased() == "torrent" {
            return true
        }
        return lower.contains(".torrent?") || lower.hasSuffix(".torrent")
    }

    nonisolated static func isTorrentSource(_ source: VideoSource) -> Bool {
        let type = (source.type ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if type == "torrent" || type == "magnet" {
            return true
        }
        return isTorrentURL(source.url)
    }

    func streamURL(for source: VideoSource) async throws -> URL {
        if let url = source.resolvedURL, url.isFileURL {
            return url
        }
        throw TorrentStreamError.unavailable
    }

    func download(source: VideoSource, to destination: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        guard let url = source.resolvedURL else { throw TorrentStreamError.invalidSource }
        if url.isFileURL {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            let name = url.lastPathComponent.isEmpty ? "video.mp4" : url.lastPathComponent
            let target = destination.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
            try fileManager.copyItem(at: url, to: target)
            progress(1.0)
            return target
        }
        throw TorrentStreamError.unavailable
    }

    func cancel(sourceURL _: String) {}

    func stopAll() {}
}

typealias TorrentStreamService = TorrentStreamFallbackService

#endif
