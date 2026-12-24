import Foundation
import SwiftUI

enum BackupFormat: String, CaseIterable, Identifiable, Sendable {
    case tachibk
    case json

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tachibk: return "Protobuf (.tachibk)"
        case .json: return "JSON lisible"
        }
    }

    var subtitle: String {
        switch self {
        case .tachibk: return "Format natif compressé en gzip, compatible avec les sauvegardes Protobuf"
        case .json: return "Fichier texte lisible, plus volumineux"
        }
    }

    var fileExtension: String {
        switch self {
        case .tachibk: return "tachibk"
        case .json: return "json"
        }
    }
}

/// Exports and restores complete or partial backups.
/// `.tachibk` files are gzip-compressed Protobuf archives matching the reference backup schema;
/// JSON files are readable payloads. Tracker tokens and downloaded video files are never exported.
@MainActor
final class BackupService: ObservableObject {
    @Published private(set) var isBusy = false
    @Published var lastError: String?
    @Published private(set) var iCloudBackups: [BackupFile] = []
    @Published private(set) var localBackups: [BackupFile] = []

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

    /// Creates a backup file in the temporary directory and returns its URL (ready for sharing).
    func exportBackup(format: BackupFormat = .tachibk, sections: BackupSections = .all) throws -> URL {
        isBusy = true
        defer { isBusy = false }
        do {
            let url = try createBackupFile(format: format, sections: sections)
            lastError = nil
            return url
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    private func createBackupFile(format: BackupFormat, sections: BackupSections) throws -> URL {
        let payload = try BackupCreator.buildPayload(
            database: database,
            settings: settings,
            extensions: extensions,
            downloads: downloads,
            sections: sections
        )
        let directory = fileManager.temporaryDirectory.appendingPathComponent("TachianimeBackups", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.timestampFormatter.string(from: Date())

        switch format {
        case .tachibk:
            let proto = BackupCreator.makeProto(from: payload, sections: sections)
            let data = try BackupCodec.encode(proto)
            let url = directory.appendingPathComponent("Tachianime-\(stamp).tachibk")
            try data.write(to: url, options: .atomic)
            return url

        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            let url = directory.appendingPathComponent("Tachianime-\(stamp).json")
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    /// Saves a backup in the app's local Documents/Tachianime/Backups folder.
    @discardableResult
    func exportBackupLocally(format: BackupFormat = .tachibk, sections: BackupSections = .all) throws -> URL {
        do {
            let localURL = try exportBackup(format: format, sections: sections)
            let directory = try localBackupsDirectory()
            let destination = directory.appendingPathComponent(localURL.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: localURL, to: destination)
            refreshLocalBackups()
            return destination
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
    }

    /// Saves a backup in iCloud Drive (Documents/Tachianime/Backups).
    @discardableResult
    func exportBackupToICloud(format: BackupFormat = .tachibk, sections: BackupSections = .all) throws -> URL {
        guard fileManager.ubiquityIdentityToken != nil else {
            let error = BackupError.iCloudUnavailable
            lastError = error.localizedDescription
            throw error
        }
        let localURL = try exportBackup(format: format, sections: sections)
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

    // MARK: - Import

    /// Restores a `.tachibk`, `.proto.gz`, `.json` or legacy `.zip` backup.
    func importBackup(
        from url: URL,
        sections: BackupSections = .all,
        mode: BackupRestoreMode = .replace
    ) async throws -> BackupImportSummary {
        isBusy = true
        defer { isBusy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            await Self.ensureDownloadedIfNeeded(url, fileManager: fileManager)
            guard fileManager.fileExists(atPath: url.path) else {
                throw BackupError.unreadableFile
            }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) {
                if values.isRegularFile == false { throw BackupError.unreadableFile }
                if let size = values.fileSize, Int64(size) > maxBackupBytes {
                    throw BackupError.unreadableFile
                }
            }
            guard let data = try? Data(contentsOf: url) else {
                throw BackupError.unreadableFile
            }

            var archive = try BackupRestorer.decode(data: data, url: url, sections: sections)
            var extraErrors = archive.errors
            var skippedExtensions = archive.skippedExtensions

            if !archive.extensionAPKs.isEmpty, sections.contains(.extensionRepositories) {
                let runtime = ExtensionRuntime(database: database)
                for (pkgName, apkData) in archive.extensionAPKs.sorted(by: { $0.key < $1.key }) {
                    do {
                        let validation = try await runtime.validate(apkData: apkData, expectedId: nil)
                        let version = validation.versionName
                            ?? (validation.metadata.version.isEmpty ? "1.0.0" : validation.metadata.version)
                        let relativePath = try DalvikExtensionStorage.saveAPK(apkData, extensionId: pkgName, version: version)
                        let name: String
                        if !validation.sourceName.isEmpty {
                            name = validation.sourceName
                        } else if !validation.metadata.name.isEmpty {
                            name = validation.metadata.name
                        } else {
                            name = pkgName
                        }
                        let record = InstalledExtension(
                            id: pkgName,
                            name: name,
                            version: version,
                            lang: validation.metadata.lang.isEmpty ? "all" : validation.metadata.lang,
                            nsfw: false,
                            icon: nil,
                            summary: nil,
                            scriptURL: nil,
                            repositoryURL: nil,
                            code: "",
                            installedAt: Date(),
                            enabled: true,
                            sha256: ExtensionRepositoryService.sha256Hex(apkData),
                            kind: .dalvikAPK,
                            packageName: validation.packageName.isEmpty ? pkgName : validation.packageName,
                            apkPath: relativePath,
                            versionCode: validation.versionCode ?? 0,
                            sources: validation.sources
                        )
                        archive.payload.extensions.append(record)
                    } catch {
                        skippedExtensions += 1
                        extraErrors.append("Extension « \(pkgName) » ignorée : \(Self.describe(error))")
                    }
                }
            }

            if archive.format != .tachibk {
                // JSON / legacy archives do not embed APK bytes: keep only extensions already installed locally.
                let available = archive.payload.extensions.filter { ext in
                    guard ext.kind == .dalvikAPK, let relativePath = ext.apkPath,
                          let apkURL = DalvikExtensionStorage.apkURL(relativePath: relativePath) else {
                        return false
                    }
                    return fileManager.fileExists(atPath: apkURL.path)
                }
                skippedExtensions += archive.payload.extensions.count - available.count
                archive.payload.extensions = available
            }

            var summary = try database.restoreBackup(
                payload: archive.payload,
                sections: sections,
                replace: mode == .replace
            )
            summary.skippedExtensions = skippedExtensions
            summary.errors = extraErrors + summary.errors
            summary.format = archive.format.rawValue

            if sections.contains(.settings), !archive.payload.settings.isEmpty {
                settings.replaceAll(archive.payload.settings)
                summary.settings = archive.payload.settings.count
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

    private func reloadStoresAfterRestore() {
        trackers.load()
        extensions.reload()
        library.reload()
        downloads.load()
        NotificationCenter.default.post(name: .tachianimeLibraryDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeExtensionsDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeTrackersDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeDownloadsDidChange, object: nil)
        NotificationCenter.default.post(name: .tachianimeHistoryDidChange, object: nil)
    }

    // MARK: - Scheduled automatic backup

    /// Runs the scheduled automatic backup when enabled and due. Stores the archive in iCloud Drive
    /// when available and selected, otherwise in the local Documents folder.
    func runScheduledBackupIfNeeded() async {
        guard settings.backupAutoEnabled else { return }
        let interval = TimeInterval(max(1, settings.backupAutoIntervalDays)) * 86_400
        if let last = settings.backupAutoLastRun, Date().timeIntervalSince(last) < interval {
            return
        }
        if settings.backupAutoICloud, fileManager.ubiquityIdentityToken != nil, iCloudBackupDirectory() != nil {
            do {
                _ = try exportBackupToICloud(format: .tachibk, sections: .all)
                settings.backupAutoLastRun = Date()
                return
            } catch {
                lastError = mapError(error).localizedDescription
            }
        }
        do {
            _ = try exportBackupLocally(format: .tachibk, sections: .all)
            settings.backupAutoLastRun = Date()
        } catch {
            lastError = mapError(error).localizedDescription
        }
    }

    // MARK: - Storage locations

    private func localBackupsDirectory() throws -> URL {
        let base = try fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base
            .appendingPathComponent("Tachianime", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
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

    private func listBackups(in directory: URL, isICloud: Bool) -> [BackupFile] {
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
            guard lower.hasSuffix(".tachibk") || lower.hasSuffix(".json") || lower.hasSuffix(".proto.gz") else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isRegularFile == false { continue }
            let size = values?.fileSize.map { Int64($0) }
            files.append(BackupFile(
                url: url,
                name: url.lastPathComponent,
                createdAt: values?.contentModificationDate,
                sizeBytes: size,
                isICloud: isICloud
            ))
        }
        return files.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    func listICloudBackups() -> [BackupFile] {
        guard fileManager.ubiquityIdentityToken != nil, let directory = iCloudBackupDirectory() else {
            return []
        }
        return listBackups(in: directory, isICloud: true)
    }

    func refreshICloudBackups() {
        iCloudBackups = listICloudBackups()
    }

    func listLocalBackups() -> [BackupFile] {
        guard let directory = try? localBackupsDirectory() else { return [] }
        return listBackups(in: directory, isICloud: false)
    }

    func refreshLocalBackups() {
        localBackups = listLocalBackups()
    }

    func deleteICloudBackup(_ file: BackupFile) throws {
        guard let directory = iCloudBackupDirectory() else {
            let error = BackupError.iCloudUnavailable
            lastError = error.localizedDescription
            throw error
        }
        do {
            try delete(file, inside: directory)
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
        refreshICloudBackups()
    }

    func deleteLocalBackup(_ file: BackupFile) throws {
        guard let directory = try? localBackupsDirectory() else {
            let error = BackupError.writeFailed("Dossier de sauvegarde local indisponible.")
            lastError = error.localizedDescription
            throw error
        }
        do {
            try delete(file, inside: directory)
        } catch {
            let mapped = mapError(error)
            lastError = mapped.localizedDescription
            throw mapped
        }
        refreshLocalBackups()
    }

    private func delete(_ file: BackupFile, inside directory: URL) throws {
        let directoryPath = directory.standardizedFileURL.path
        let filePath = file.url.standardizedFileURL.path
        guard filePath.hasPrefix(directoryPath + "/") else {
            let error = BackupError.writeFailed("Fichier de sauvegarde hors du dossier autorisé.")
            lastError = error.localizedDescription
            throw error
        }
        do {
            if fileManager.fileExists(atPath: filePath) {
                try fileManager.removeItem(at: file.url)
            }
        } catch {
            let mapped = BackupError.writeFailed(error.localizedDescription)
            lastError = mapped.localizedDescription
            throw mapped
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

    private static func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    private func mapError(_ error: Error) -> Error {
        if let backupError = error as? BackupError {
            return backupError
        }
        return BackupError.writeFailed(Self.describe(error))
    }
}
