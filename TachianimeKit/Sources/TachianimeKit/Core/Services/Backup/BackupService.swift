import Foundation
import SwiftUI
import ZIPFoundation

enum BackupFormat: String, CaseIterable, Identifiable, Sendable {
    case json
    case zip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .json: return "JSON"
        case .zip: return "Archive ZIP"
        }
    }

    var fileExtension: String {
        switch self {
        case .json: return "json"
        case .zip: return "zip"
        }
    }
}

/// Exports and restores the local database, settings and extensions as JSON or ZIP backups.
@MainActor
final class BackupService: ObservableObject {
    @Published private(set) var isBusy = false
    @Published var lastError: String?
    @Published private(set) var iCloudBackups: [BackupFile] = []

    let database: AppDatabase
    let settings: AppSettings
    let extensions: ExtensionManager
    let trackers: TrackerManager
    let library: LibraryStore
    let downloads: DownloadManager

    private let fileManager = FileManager.default
    private let maxBackupBytes: Int64 = 100 * 1024 * 1024

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init(
        database: AppDatabase,
        settings: AppSettings,
        extensions: ExtensionManager,
        trackers: TrackerManager,
        library: LibraryStore,
        downloads: DownloadManager
    ) {
        self.database = database
        self.settings = settings
        self.extensions = extensions
        self.trackers = trackers
        self.library = library
        self.downloads = downloads
    }

    // MARK: - Export

    func exportBackup(format: BackupFormat = .json) throws -> URL {
        isBusy = true
        defer { isBusy = false }
        do {
            let url = try createBackupFile(format: format)
            lastError = nil
            return url
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    private func createBackupFile(format: BackupFormat) throws -> URL {
        var payload = try database.snapshotForBackup()
        payload.formatVersion = BackupPayload.currentFormatVersion
        payload.createdAt = Date()
        payload.appVersion = currentAppVersion
        payload.settings = settings.allValues()

        let directory = fileManager.temporaryDirectory.appendingPathComponent("TachianimeBackups", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.timestampFormatter.string(from: Date())

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(payload)

        switch format {
        case .json:
            let url = directory.appendingPathComponent("Tachianime-\(stamp).tachibackup.json")
            try jsonData.write(to: url, options: .atomic)
            return url

        case .zip:
            let staging = directory.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
            try? fileManager.removeItem(at: staging)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: staging) }

            try jsonData.write(to: staging.appendingPathComponent("backup.json"), options: .atomic)

            let extensionsDirectory = staging.appendingPathComponent("extensions", isDirectory: true)
            let apkDirectory = extensionsDirectory.appendingPathComponent("apk", isDirectory: true)
            if !payload.extensions.isEmpty {
                try fileManager.createDirectory(at: extensionsDirectory, withIntermediateDirectories: true)
                for installed in payload.extensions {
                    if installed.kind == .dalvikAPK {
                        guard let relativePath = installed.apkPath,
                              let apkURL = DalvikExtensionStorage.apkURL(relativePath: relativePath),
                              fileManager.fileExists(atPath: apkURL.path) else {
                            continue
                        }
                        try fileManager.createDirectory(at: apkDirectory, withIntermediateDirectories: true)
                        let destination = apkDirectory.appendingPathComponent(Self.safeFileName(installed.id) + ".apk")
                        if fileManager.fileExists(atPath: destination.path) {
                            try fileManager.removeItem(at: destination)
                        }
                        try fileManager.copyItem(at: apkURL, to: destination)
                    } else {
                        let fileName = Self.safeFileName(installed.id) + ".js"
                        try installed.code.write(
                            to: extensionsDirectory.appendingPathComponent(fileName),
                            atomically: true,
                            encoding: .utf8
                        )
                    }
                }
            }

            let manifest: [String: Any] = [
                "formatVersion": payload.formatVersion,
                "createdAt": Self.isoFormatter.string(from: payload.createdAt),
                "appVersion": payload.appVersion,
                "anime": payload.anime.count,
                "episodes": payload.episodes.count,
                "categories": payload.categories.count,
                "history": payload.history.count,
                "extensions": payload.extensions.count,
                "repositories": payload.repositories.count,
                "savedSearches": payload.savedSearches.count,
                "trackerLinks": payload.trackerLinks.count,
                "downloads": payload.downloads.count
            ]
            let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try manifestData.write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)

            let zipURL = directory.appendingPathComponent("Tachianime-\(stamp).tachibackup.zip")
            if fileManager.fileExists(atPath: zipURL.path) {
                try fileManager.removeItem(at: zipURL)
            }
            let archive = try Archive(url: zipURL, accessMode: .create)
            if let enumerator = fileManager.enumerator(
                at: staging,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                var files: [URL] = []
                for case let fileURL as URL in enumerator {
                    let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                    if values?.isRegularFile == true {
                        files.append(fileURL)
                    }
                }
                files.sort { $0.path < $1.path }
                let prefix = staging.path.hasSuffix("/") ? staging.path : staging.path + "/"
                for fileURL in files {
                    let relative = String(fileURL.path.dropFirst(prefix.count))
                    try archive.addEntry(with: relative, fileURL: fileURL, compressionMethod: .deflate)
                }
            }
            return zipURL
        }
    }

    // MARK: - Import

    func importBackup(from url: URL) async throws -> BackupImportSummary {
        isBusy = true
        defer { isBusy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            await Self.ensureDownloadedIfNeeded(url, fileManager: fileManager)
            var payload = try loadPayload(from: url)
            guard payload.formatVersion <= BackupPayload.currentFormatVersion else {
                throw BackupError.unsupportedFormat(payload.formatVersion)
            }
            try restoreAPKArchives(from: url, payload: &payload)
            // APK extensions whose archive is not available on this device are skipped and counted.
            let availableExtensions = payload.extensions.filter { ext in
                guard ext.kind == .dalvikAPK else { return true }
                guard let relativePath = ext.apkPath,
                      let apkURL = DalvikExtensionStorage.apkURL(relativePath: relativePath) else {
                    return false
                }
                return fileManager.fileExists(atPath: apkURL.path)
            }
            let skippedExtensions = payload.extensions.count - availableExtensions.count
            payload.extensions = availableExtensions
            var summary = try database.restore(payload: payload, replaceExisting: true)
            summary.skippedExtensions = skippedExtensions
            if !payload.settings.isEmpty {
                settings.replaceAll(payload.settings)
                summary.settings = payload.settings.count
            }
            reloadStoresAfterRestore()
            lastError = nil
            return summary
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    private func loadPayload(from url: URL) throws -> BackupPayload {
        guard fileManager.fileExists(atPath: url.path) else {
            throw BackupError.unreadableFile
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) {
            if values.isRegularFile == false { throw BackupError.unreadableFile }
            if let size = values.fileSize, Int64(size) > maxBackupBytes {
                throw BackupError.unreadableFile
            }
        }
        let ext = url.pathExtension.lowercased()
        var isZip = ext == "zip"
        if ext != "zip" && ext != "json" {
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                throw BackupError.unreadableFile
            }
            let magic = (try? handle.read(upToCount: 4)) ?? Data()
            try? handle.close()
            isZip = magic.starts(with: [0x50, 0x4B, 0x03, 0x04])
        }
        if isZip {
            return try loadPayloadFromZip(url)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw BackupError.unreadableFile
        }
        return try decodePayload(data)
    }

    private func loadPayloadFromZip(_ url: URL) throws -> BackupPayload {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw BackupError.invalidArchive
        }
        var payloadEntry: Entry?
        for entry in archive {
            if entry.type == .file, entry.path == "backup.json" || entry.path.hasSuffix("/backup.json") {
                payloadEntry = entry
                break
            }
        }
        guard let entry = payloadEntry else {
            throw BackupError.invalidArchive
        }
        if entry.uncompressedSize > UInt64(maxBackupBytes) {
            throw BackupError.unreadableFile
        }
        let tempURL = fileManager.temporaryDirectory.appendingPathComponent("tachianime-import-\(UUID().uuidString).json")
        defer { try? fileManager.removeItem(at: tempURL) }
        do {
            _ = try archive.extract(entry, to: tempURL)
        } catch {
            throw BackupError.invalidArchive
        }
        guard let data = try? Data(contentsOf: tempURL) else {
            throw BackupError.unreadableFile
        }
        return try decodePayload(data)
    }

    /// Restores APK archives stored in a ZIP backup (`extensions/apk/<id>.apk`) into the
    /// on-device extension storage and updates the restored records with their relative path.
    private func restoreAPKArchives(from url: URL, payload: inout BackupPayload) throws {
        guard let archive = try? Archive(url: url, accessMode: .read) else { return }
        var indexesByBaseName: [String: Int] = [:]
        for (index, ext) in payload.extensions.enumerated() where ext.kind == .dalvikAPK {
            indexesByBaseName[Self.safeFileName(ext.id)] = index
        }
        guard !indexesByBaseName.isEmpty else { return }
        for entry in archive {
            guard entry.type == .file else { continue }
            let path = entry.path
            guard path.hasPrefix("extensions/apk/"), path.lowercased().hasSuffix(".apk") else { continue }
            if entry.uncompressedSize > UInt64(maxBackupBytes) { continue }
            let baseName = String((path as NSString).lastPathComponent.dropLast(4))
            guard let index = indexesByBaseName[baseName] else { continue }
            let tempURL = fileManager.temporaryDirectory.appendingPathComponent("tachianime-apk-\(UUID().uuidString).apk")
            defer { try? fileManager.removeItem(at: tempURL) }
            do {
                _ = try archive.extract(entry, to: tempURL)
                let data = try Data(contentsOf: tempURL)
                guard !data.isEmpty else { continue }
                var record = payload.extensions[index]
                let relativePath = try DalvikExtensionStorage.saveAPK(data, extensionId: record.id, version: record.version)
                record.apkPath = relativePath
                payload.extensions[index] = record
            } catch {
                continue
            }
        }
    }

    private func decodePayload(_ data: Data) throws -> BackupPayload {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let payload = try? isoDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        let plainDecoder = JSONDecoder()
        if let payload = try? plainDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        let epochDecoder = JSONDecoder()
        epochDecoder.dateDecodingStrategy = .secondsSince1970
        if let payload = try? epochDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        // Last resort: mixed ISO-8601, fractional seconds and numeric timestamps inside the same file.
        let tolerantDecoder = JSONDecoder()
        tolerantDecoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self), let date = DateParser.parse(string) {
                return date
            }
            if let value = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date de sauvegarde illisible.")
        }
        if let payload = try? tolerantDecoder.decode(BackupPayload.self, from: data) {
            return payload
        }
        throw BackupError.unreadableFile
    }

    private func reloadStoresAfterRestore() {
        trackers.load()
        extensions.reload()
        library.reload()
        downloads.load()
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeExtensionsDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeDownloadsDidChange, object: nil)
    }

    // MARK: - iCloud Drive

    func exportBackupToICloud(format: BackupFormat = .json) throws -> URL {
        guard fileManager.ubiquityIdentityToken != nil else {
            let error = BackupError.iCloudUnavailable
            lastError = error.localizedDescription
            throw error
        }
        let localURL = try exportBackup(format: format)
        guard let directory = iCloudBackupDirectory() else {
            let error = BackupError.iCloudUnavailable
            lastError = error.localizedDescription
            throw error
        }
        let destination = directory.appendingPathComponent(localURL.lastPathComponent)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: localURL, to: destination)
        } catch {
            let mapped = BackupError.writeFailed(error.localizedDescription)
            lastError = mapped.localizedDescription
            throw mapped
        }
        refreshICloudBackups()
        return destination
    }

    func listICloudBackups() -> [BackupFile] {
        guard fileManager.ubiquityIdentityToken != nil, let directory = iCloudBackupDirectory() else {
            return []
        }
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .fileSizeKey,
            .isRegularFileKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var files: [BackupFile] = []
        for url in urls {
            let lower = url.lastPathComponent.lowercased()
            guard lower.hasSuffix(".json") || lower.hasSuffix(".zip") else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isRegularFile == false { continue }
            let size = values?.fileSize.map { Int64($0) }
            files.append(BackupFile(
                url: url,
                name: url.lastPathComponent,
                createdAt: values?.contentModificationDate,
                sizeBytes: size,
                isICloud: true
            ))
        }
        return files.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    func refreshICloudBackups() {
        iCloudBackups = listICloudBackups()
    }

    func deleteICloudBackup(_ file: BackupFile) throws {
        guard let directory = iCloudBackupDirectory() else {
            let error = BackupError.iCloudUnavailable
            lastError = error.localizedDescription
            throw error
        }
        let directoryPath = directory.standardizedFileURL.path
        let filePath = file.url.standardizedFileURL.path
        guard filePath.hasPrefix(directoryPath + "/") else {
            let error = BackupError.writeFailed("Fichier de sauvegarde hors du dossier iCloud.")
            lastError = error.localizedDescription
            throw error
        }
        do {
            if fileManager.fileExists(atPath: filePath) {
                try fileManager.removeItem(at: file.url)
            }
            refreshICloudBackups()
        } catch {
            let mapped = BackupError.writeFailed(error.localizedDescription)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    private func iCloudBackupDirectory() -> URL? {
        guard let container = fileManager.url(forUbiquityContainerIdentifier: nil) else { return nil }
        let directory = container
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Tachianime", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            return nil
        }
    }

    /// Waits without blocking the main actor when an iCloud Drive backup is not yet materialized locally.
    private nonisolated static func ensureDownloadedIfNeeded(_ url: URL, fileManager: FileManager) async {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return }
        guard values.isUbiquitousItem == true else { return }
        if values.ubiquitousItemDownloadingStatus == .current { return }
        try? fileManager.startDownloadingUbiquitousItem(at: url)
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if Task.isCancelled { return }
            let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
            if status == .current || status == nil { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    // MARK: - Helpers

    private var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? BackupPayload.appVersion
    }

    private static func safeFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        var result = ""
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
        }
        return result.isEmpty ? "extension" : result
    }

    private func mapError(_ error: Error) -> Error {
        if let backupError = error as? BackupError {
            return backupError
        }
        return BackupError.writeFailed(error.localizedDescription)
    }
}
